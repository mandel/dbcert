# Pull request: dbcert as a JavaScript library, on Rocq 9.3

A draft description for proposing mandel/dbcert `next` to dbcert/dbcert
`main` (74641df). It is written for the dbcert maintainers, who were not
part of the work; the other files of this repository have the details.
The title and body below are what to paste.

---

**Title:** A verified SQL compiler you can call from JavaScript, on Rocq 9.3

## What this adds

DBCert compiles SQL to JavaScript through a chain whose middle is proved
correct in Rocq. Until now it was a command-line tool. This makes it a
library as well, with an API close to alasql's: synchronous, in memory,
no I/O.

```js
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
byBoss();   // compiled once, cached, reusable
```

* **The library** (`src/lib/index.mts`, TypeScript compiled to an ES
  module): `exec`, `compile`, tables as parameters (`from ?`), value
  parameters, `insert`, `update` and `delete` (unverified; see below),
  `precompile` and `load` for pages whose Content-Security-Policy forbids
  `new Function`, errors that name the construct at fault and its
  position.
* **The compiler in JavaScript** (`src/dbcert.js`), the same OCaml
  extracted from Rocq, built with js_of_ocaml. It runs in Node.js and in
  browsers; it produces the same code as the native build, byte for byte.
* **The npm package `dbcert`**: one ES module implementation, loadable
  with `import` and, on Node.js 22.12 or later, with `require`, with
  TypeScript types. Not published: see the questions below.
* **A demo page** (`src/demo/`): SQL and JSON in, the result table and
  the generated code out.
* **Documentation**: the README says what is verified and what is
  trusted, the SQL dbcert accepts, its size and speed, and how to rebuild
  from the Rocq sources; `DATA-MODEL.md` says how SQL values become
  JavaScript values and where the verified semantics differs from
  standard SQL, and a test checks each of its claims.

**The command line is unchanged.** `dbcert file.sql`, `dbcert -link`, and
`node src/dbcertRun.js` work as before, and the golden files show that
the code generated for every test query is the same as before, apart
from what Q\*cert's newer code generator changed (below).

## What is verified, and what is not

The theorem is still `sql_query_to_imp_no_opt_is_sound` in
`src/theories/ToEJson.v`, and **its statement is unchanged**. It covers
the path from the SQLCoq query to ImpEJson, through SQL algebra and
NRAᵉ, without the optimizer: for every well-sorted, well-typed and
complete instance, the ImpEJson program returns a permutation of what
SQLFormalSemantics' `eval_sql_query` gives. The library uses that path
(the optimizer, `-optim` on the command line, is not covered).

Not covered, and trusted: the SQL parser and its translation to SQLCoq,
the check that refuses what the semantics leaves undefined,
`imp2JS` (Q\*cert's ImpEJson to JavaScript printer), Q\*cert's
JavaScript runtime, the marshalling between JavaScript values and the
runtime's, js_of_ocaml, and the JavaScript engine. `insert`, `update` and
`delete` are not verified at all: the library plans them in OCaml and
runs them on its tables; only the queries inside them go through the
verified path. The README's "What is verified, and what is trusted" lists
these by file, with the axioms `Print Assumptions` reports, and `make -C
src assumptions` prints them.

## Proof obligations

* No lemma, theorem, definition or axiom of dbcert changed. One
  notation did: `query_imp` in `ToEJson.v` spells out the arguments of
  Q\*cert's `query` type, which Q\*cert `master` changed from instances to
  types (`DECISIONS.md` D25). The statement guard, `upstream/check-statements.py`,
  reports exactly that one difference against `main`.
* Two proof-script lines changed, `apply` to `exact`, in the theorem's
  proof (D25).
* In `src/extraction/SQLJSExtraction.v`, the extraction directives
  follow Q\*cert: Rocq strings become OCaml strings, and `Z.frexp` is
  realized directly so that no primitive integer is extracted (D25,
  D34). Extraction directives say what OCaml a constant becomes; they
  state nothing in Rocq, and the guard sorts them apart.
* `Admitted`: 0. `admit`: 0. CI checks it on every push.

## Dependencies

dbcert moves from Coq 8.11 and Q\*cert v2.1.1 to Rocq 9.3 and Q\*cert
`master`. That needed ports of its three Rocq dependencies, which are on
branches of forks and mirrors and are described, with their rationale,
in [`upstream/README.md`](README.md):

| Dependency | Branch | Proposed upstream |
|---|---|---|
| Q\*cert | mandel/qcert `next` | to querycert/qcert `master`, first |
| SQLFormalSemantics | mandel/SQLFormalSemantics `next-with-floats` | then |
| SQLToNRACert | mandel/sqltonracert `next` | then |
| JsAst | querycert/jsast `v4.0.0`, as released | |

None of them changes a statement; the guard checks each branch against
its upstream base. Two of the changes are bug fixes found by dbcert's
tests: Q\*cert's JavaScript runtime computed `except` and `intersect`
wrongly for some inputs (mandel/qcert#4), and SQLToNRACert's grammar
parsed `union`, `intersect` and `except` right-associatively
(mandel/sqltonracert#3).

Until those are merged and released, `coq-dbcert.opam` pins them with
`pin-depends`, and CI reads two of the forks, which are private, with the
`FORKS_TOKEN` secret. This pull request should be merged after them, with
its pins moved to the upstream repositories.

## How to review

The branch is about fifty commits over `main`; each phase was reviewed as its own
pull request on mandel/dbcert, and reading them in order is easier than
reading the whole diff. Phases 0 to 2 were committed directly, before
the pull-request workflow:

| Phase | What | Where |
|---|---|---|
| 0 | the build reproduced, golden files, `ARCHITECTURE.md`, `DECISIONS.md` | d8c4186, 0fc6032 |
| 1 | the compiler as a pure OCaml function; the command line a wrapper over it | 1f69eae |
| — | Rocq 9.0 and Q\*cert `master` | 6e08fd6, 8e85fea, and the commits around them |
| 2 | the SQL front end linked without Rocq; the compiler built with js_of_ocaml | 2cc478c, 040cb59, 22d61bf |
| 3 | the runtime as an ES module; loading and precompiling queries; NULL results; the data model, tested | [#3](https://github.com/mandel/dbcert/pull/3), [#4](https://github.com/mandel/dbcert/pull/4), [#5](https://github.com/mandel/dbcert/pull/5), [#6](https://github.com/mandel/dbcert/pull/6) |
| 4 | refusing what the semantics leaves undefined; columns and schema; the `DBCert` library; error messages; `from ?`; `insert`, `update`, `delete` | [#7](https://github.com/mandel/dbcert/pull/7) to [#12](https://github.com/mandel/dbcert/pull/12) |
| 5 | the corpus through the library; property tests; differential tests against SQLite and alasql; CI | [#13](https://github.com/mandel/dbcert/pull/13) to [#16](https://github.com/mandel/dbcert/pull/16) |
| — | Rocq 9.3 | [#17](https://github.com/mandel/dbcert/pull/17) |
| 6 | the npm package; the demo page; the README; this description | [#18](https://github.com/mandel/dbcert/pull/18) to [#21](https://github.com/mandel/dbcert/pull/21) |
| — | OCaml 5; CI retries reading the forks | [#22](https://github.com/mandel/dbcert/pull/22), [#23](https://github.com/mandel/dbcert/pull/23) |

Most of the line count is generated or recorded, not written: the golden
JavaScript files (`src/tests/golden/`, the expected output of the test
queries), `src/tests/package-lock.json`, and the decision and progress
logs. `DECISIONS.md` records each choice, with the alternatives and why;
`PROGRESS.md` records what was done and checked, phase by phase.

## Checks

CI (`.github/workflows/ci.yml`) builds everything from a clean opam
switch with Rocq 9.3.1, and runs:

* no `Admitted` or `admit` in dbcert's theories, and the statement
  guard's self-test;
* the native build, its unit tests and the golden files;
* the js_of_ocaml build and the Node.js suites: the same golden files,
  the runtime against its Rocq definitions, the data model's claims, the
  library, and the test corpus through the library;
* property tests of the marshalling (fast-check, 1000 runs each);
* differential tests: 1173 comparisons with SQLite and 212 with alasql,
  over hand-written and generated queries;
* the library and the demo page in headless Chromium;
* the npm package, installed from its tarball, from ES modules, CommonJS
  and TypeScript.

## Known limits

* **The SQL dialect is SQLToNRACert's.** Keywords are lowercase, each
  statement ends with `;`, and every table is declared with `create
  table` before it is used. `SELECT * FROM t` with an undeclared `t`, as
  alasql takes it, is refused.
* **No `order by`, `distinct`, `like`, `min`, `/`, scalar subqueries
  or `join`**, and no floats or dates, among others: the README's "The
  SQL dbcert accepts" lists what is in and out. What the verified semantics leaves undefined is refused with an
  explanation rather than compiled to something unproved.
* **Integer literals and integer parameters** must be within
  ±2147483647 under js_of_ocaml, where OCaml integers have 32 bits (D35).
* **Generated code grows exponentially** with the size of some
  expressions: `a + a + … + a` with 12 terms is 61 MB (D36). This is the
  compiler's, in both builds.
* **The optimizer is not verified**, and the library does not use it.
* **Q\*cert's WebAssembly backend** cannot be installed with Rocq 9.3:
  its `wasm` 1.0.1 library needs OCaml < 4.13. dbcert does not use it.
* The check that refuses undefined constructs, `src/extraction/sql_check.ml`,
  is OCaml. Moving it into Rocq, with a proof that what it accepts is
  defined, is the natural next step.

## Questions for the maintainers

1. **The npm name and the first version.** `package.json` names the
   package `dbcert`, version 0.1.0, and points at dbcert/dbcert. Is that
   the name you want, and who publishes it? `npm pack` builds it from the
   Rocq sources (`prepack`), so publishing needs the opam switch.
2. **History.** Keep the commits, which follow the phases above, or
   squash them?
3. **The README.** It was updated in place, keeping its structure; the
   new sections are the library, the demo, what is verified, the SQL
   subset, size and speed, and rebuilding.

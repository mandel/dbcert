# PROGRESS.md

## Phase 0 — Baseline: done

| Step | Status | Notes |
|---|---|---|
| 0.1 Clone dbcert, sqltonracert, querycert, SQLFormalSemantics, JsAst | **done** | Q*cert `v2.1.1` and `master`, JsAst all tags, and the two FormalData repositories through the user's GitHub mirrors `mandel/sqlformalsemantics` (`with-floats` @ ed00030) and `mandel/sqltonracert` (`main` @ 7d64ca2), because framagit is unreachable here (DECISIONS D1). |
| 0.1 Read every README, opam file, Makefile, dune file | **done** | all five repositories. |
| 0.1 ARCHITECTURE.md | **done** | every entry point now read from source; nothing inferred. |
| 0.2 Build with the README pins | **done** | OCaml 4.09.1, Coq 8.11.2, JsAst 2.0.0, Q*cert v2.1.1, SQLFS `with-floats`, SQLToNRACert `main`, all built from source without opam (DECISIONS D5). |
| 0.2 `dbcert src/tests/simple/org1.sql` and the Node run | **done** | `dbcert -link tests/simple/org1.sql` then `node ./dbcertRun.js tests/simple/org1.js tests/simple/db1.json` reproduces the README output. |
| 0.2 Golden files | **done** | `src/tests/golden/` (90 files) plus the harness `src/tests/run-golden.sh`; `./tests/run-golden.sh` passes on all 8 cases (DECISIONS D6). |
| 0.3 Rocq port assessment | **done** | DECISIONS D4. |
| 0.3 Options A/B and recommendation | **done** | Option A recommended and chosen by the user. |
| Proof audit | **done** | DECISIONS D-A0: 0 `Admitted` and 0 `admit.` in all five repositories; 3 axioms in SQLToNRACert's `AxiomFloat.v` plus dbcert's `FAAC`. |

### Baseline numbers

| Measurement | Value |
|---|---|
| Extracted OCaml (`src/extraction/sql_query_to_js.ml`) | 80 905 lines, 5.1 MB |
| `dbcert` native binary | 24 MB |
| `tests/unit.sql` | 54 of 58 queries compile; the 4 failures are the documented unsupported ones |
| `tests/null`, `tests/nested` | 4 of 4 and 11 of 11 compile, results match the expectations recorded in those files |
| Coq `Admitted` / `admit.` across all five repositories | 0 / 0 |

## Phase 1 — Compiler as a pure OCaml function: done

| Step | Status | Notes |
|---|---|---|
| Expose `compile_sql : string -> (string, error) result`, no filesystem/Unix/process dependencies | **done** | `src/extraction/dbcert_lib.mli`, with `compile_all` beside it for multi-query input (DECISIONS D7). Grepping the library sources for I/O returns nothing (D8). |
| Make the CLI a thin wrapper | **done** | `src/extraction/dbcert.ml` is now argument parsing, reading the input and writing the outputs. Its output is byte-identical: the Phase 0 golden files pass unchanged. |
| Confirm the extracted number representation | **done** | `nat` and `Z` extract to native `int`, floats to native `float`, no Zarith (DECISIONS D2), and there is now a test pinning the literal range and the refusal beyond it (D9). |
| OCaml unit tests against the golden files | **done** | `src/tests/test_compile_sql.ml`, 85 checks, 0 failures. `make test` runs it and then the golden harness. |

### Phase 1 numbers

| Measurement | Value |
|---|---|
| Unit tests | 85 checks, 0 failures |
| Golden-file cases after the refactoring | 8 of 8 pass, byte-identical |
| Files changed | 4 OCaml files, the Makefile, `.gitignore` |
| `.v` files touched | 0 |
| `Admitted` / `admit.` introduced | 0 / 0 |

## Phase 2 — js_of_ocaml build: done

Deferred on 2026-09-21 until the chain built on current Rocq (DECISIONS
D10), then done on 2026-12-16.

| Step | Status | Notes |
|---|---|---|
| Link no Rocq library | **done** | The SQL front end comes from the new findlib package `plugins_datacert.frontend` on SQLToNRACert `next` (fb6ff71, DECISIONS D33), and `Z.frexp` gets its own extraction realizer instead of the Rocq kernel's `Uint63`/`Float64` (D34, the user's choice). |
| `compileSQL` exported with `Js.export` | **done** | `src/extraction/dbcertJS.ml`, `make -C src js` → `src/dbcert.js`. Returns `{ ok }` or `{ error }`, never throws (D35). |
| Byte-identical to the native build on every golden test | **done** | `make -C src test-js` runs `test_compile_sql` compiled to JavaScript: 85 of 85. Plus 11 interface checks in `tests/test_dbcert_js.js`. |
| Unix/Str, Zarith, missing primitives | **done** | No Zarith on the path (D2). js_of_ocaml reports no warning and no missing primitive; `bigstringaf`'s own JavaScript primitives are passed in. |
| Deep recursion | **measured** | 200 nested subqueries under Node's default stack; overflow is returned as an `error` (D35). |
| Bundle size, `--opt 3`, dead-code elimination | **done** | 1.12 MB, 214 KB gzipped (D35). |
| wasm_of_ocaml | **on paper** | Not installable here (no opam, no Binaryen); trade-off in D35. |

### Phase 2 numbers

| Measurement | Value |
|---|---|
| `dbcert.js` (`--opt 3`) | 1 122 255 B, 213 852 B gzipped |
| JavaScript build vs golden files | 85 of 85 checks, byte-identical |
| Interface checks (`test_dbcert_js.js`) | 11 of 11 |
| Native build (`make test`) | 85 of 85 checks, 8 of 8 golden cases |
| Native binary | 10 MB, no Rocq library linked |
| Largest integer literal | 2^31−1 in JavaScript, 2^62−1 natively (D35) |
| `.v` files touched | 1 (`SQLJSExtraction.v`, an extraction directive) |
| `Admitted` / `admit.` | 0 / 0 |

Found on the way, not fixed (open items below): generated code grows
exponentially with expression size, in both builds (D36); the native
command line crashes on an integer literal beyond 2^62−1 (D35).

## Phase 4 — Library API: done

Pull requests into `next`, one per step.

| Step | Status | Notes |
|---|---|---|
| Reject at compile time what the verified semantics leaves undefined, naming the construct | merged (#7) | `src/extraction/sql_check.ml` (D41). String order, `like`, boolean `=`, mixed types, arithmetic and aggregates on non-integers. Also found and rejected: set operations and `in` over `table t` / `select *` returned no row, whatever the data. |
| Result column names and the schema from the compiler | merged (#8) | `compile(sql)` in `dbcert.js`: `{ code, columns, tables }`; `queryExec(query, db, columns)` names columns as the query does, fixing the `_` mangling (D37, D42). |
| The `DBCert` class in TypeScript: `tables`, `exec`, `compile` | merged (#9) | `src/lib/index.mts`: schema, rows checked against it, NULLs in the verified encoding, `?` parameters, prepared statements, precompile/load for CSP (D43). Also: `dbcert.js` no longer leaves js_of_ocaml's two globals behind (correcting D38). |
| Error messages that name the construct, for every refusal | merged (#10) | `src/extraction/sql_explain.ml` (D44): positions and hints for lexing and syntax errors, a missing `;` refused, the typing pass's exceptions and the verified checks' SQL-algebra dumps replaced by explanations in terms of the query. |
| `?` in the place of a table (`from ?`), as in the brief's example | merged (#11) | Missed in #9 though Phase 4 was reported done (D45). Columns told from the rows. The grammar reads `?` ([mandel/sqltonracert#2](https://github.com/mandel/sqltonracert/pull/2)); dbcert binds parameters in the parsed query, and the library never reads SQL text (D47). |
| `insert`, `update`, `delete`, unverified | merged (#12) | The brief's DML, also missed in #9 (D46). The grammar reads them; `src/extraction/sql_prepare.ml` plans them, with `where`, computed `set` values and `insert ... select` as a query the verified compiler compiles; the library applies the plan in JavaScript; `exec` runs statements in order, all or nothing. |

### Phase 4 numbers

| Measurement | Value |
|---|---|
| Runtime checks (`test_queryExec.js`) | 25 of 25 |
| Native unit tests | 185 of 185: 13 checks of `parse` and `prepare` (D47); 4 queries of `tests/unit.sql` now rejected, their golden JavaScript removed (#7); the explanation blames nothing in 87 queries that compile (D44) |
| Golden cases | 8 of 8; `unit.out` changes for those 4 queries (#7), and for the messages of the 4 the verified compiler refuses (D44) |
| JavaScript build vs golden files | 185 of 185 (the same tests, under Node.js) |
| Interface checks (`test_dbcert_js.js`) | 39 of 39 |
| Data-model checks (`test_data_model.js`) | 68 of 68 |
| Library checks (`test_lib.mjs`) | 45 of 45, including agreement with all 7 golden `.run` files |
| `.v` files touched | 0 |
| `Admitted` / `admit.` | 0 / 0 |

## Phase 5 — Tests and CI: done

Pull requests into `next`, one per step.

| Step | Status | Notes |
|---|---|---|
| The `src/tests` corpus through the library | **PR** | `src/tests/test_corpus.mjs` (D48): for each of the 78 corpus queries, `parse` and `prepare` give the command line's golden code byte for byte, or its golden refusal message (8); `DBCert.exec` gives the golden rows for the 20 with a database. The golden-rows check moves there from `test_lib.mjs`. |
| Property tests for marshalling round-trips | **PR** | `src/tests/test_properties.mjs` (D49), 11 fast-check properties: rows, bigints, table and value parameters, `where` on text and integers, `insert` and `update`, Unicode. They found that js_of_ocaml's string conversions lose U+10FC00–U+10FFFF going in and U+D7FF coming out; `dbcertJS.ml` now uses the engine's UTF-8 codec, and refuses text with a lone surrogate. |
| Differential tests against SQLite (better-sqlite3), and alasql where semantics agree | **PR** | `src/tests/test_differential.mjs` (D52): 91 hand-written and 300 generated queries (seeded), each on three databases, 1173 comparisons with SQLite and 212 with alasql; dbcert's §4 differences go through model queries written from the documentation. alasql is not the reference where it has known bugs: `not in` with a NULL (AlaSQL#1414) and aggregates of an enclosing query's columns (AlaSQL#1416), where dbcert and SQLite give SQL's result; both are hand-written cases, and the generator now makes the second. They found three bugs in Q*cert's JavaScript runtime (`intersect`/`except` depending on row order, `max` returning the number 0; D50, `upstream/qcert-js-bag-operations.patch`, with `tests/test_runtime.mjs` checking the runtime against Bag.v), set operations parsed right-associatively (D51, `upstream/sqltonracert-setop-precedence.patch`), the verified semantics' `in` on tuples with NULLs (a new §4 row) and four loosely worded refusals (§3). Both patches are merged, as mandel/qcert#4 and mandel/sqltonracert#3. |
| GitHub Actions: opam switch, extraction, jsoo, OCaml tests, JS tests in Node and headless Chromium | **#16** | `.github/workflows/ci.yml` and `src/tests/test_browser.mjs` (D53), dry-run step by step on a clean opam switch. That first opam install of the chain found two problems upstream, fixed by mandel/qcert#5 (the WebAssembly backend becomes the optional `coq-qcert-wasm`), mandel/sqltonracert#4 and mandel/SQLFormalSemantics#2 and #3 (`rocq makefile`; dbcert's own `src/Makefile` too), all merged, and js_of_ocaml 6's renamed global, fixed in `dbcertJS.ml`. Every suite passes on the git pins. |

## Phase 6 — Packaging and docs: done

Merged into `next` through mandel/dbcert#18 to #21, and #24 for the
PR description, which `.gitignore` had kept out of #21. Alongside them,
#23 gives CI's reading of the forks a time limit and four tries, after
#20 failed twice on a GitHub outage before building anything.

| Step | Status | Notes |
|---|---|---|
| `package.json`: ESM, CommonJS and TypeScript types | **#18** | The npm package `dbcert` (D55): one ES module for `import` and `require` (Node.js ≥ 22.12), types for both, `dbcert/compiler` for bundlers, `prepack` builds. `make -C src test-package` packs, installs and uses it, in CI. |
| Browser demo page | **#19** | `src/demo/` (D56): CREATE TABLE statements, tables as JSON and SQL in, a result table out, with seven examples and the compiled code. `make -C src test-browser` checks each example in Chromium against the page's `run` under Node.js. |
| README: verified and unverified, the SQL subset, bundle size, rebuilding from the Rocq sources | **#20** | D57. The README overstated what is proved: the theorem stops at ImpEJson, and `imp2JS` is trusted; it now says so, with the theorem's axioms (`make -C src assumptions`). |
| PR description for the maintainers, and the upstream patches with their rationale | **#21**, **#24** | D58. `upstream/dbcert-pull-request.md` is the description for proposing `next` to dbcert/dbcert; `.gitignore`'s `dbcert-*` kept it out of #21, so it is committed in #24, with an exception for it. `upstream/README.md` is now one section per upstream repository: the branch to propose, its base, each change with its fork PR and rationale, the order, and the statement guard's results against the upstream bases (0 statements changed in the dependencies; in dbcert, the one approved notation). The guard has two more buckets, hints and extraction directives, and its self-test (19 cases) runs in CI. The patch files are removed, all merged into the fork branches; the js_of_ocaml one was fixed upstream in 6.1.0. |

## Phase 3 — Runtime and execution: done

Merged into `next` through mandel/dbcert#3, #4 and #6. #5 was merged
into its stacked base after #4 had gone in, so its commit reached `next`
through #6.

| Step | Status | Notes |
|---|---|---|
| Runtime as an ES module, no globals, no Node.js API; CLI runner separate | **#3** | `src/runtime/queryExec.mjs`; two implicit globals removed; `dbcertRun.js` stays CommonJS (DECISIONS D37). |
| Loader with `new Function` | **#4** | `src/runtime/loader.mjs`, `loadQuery` (D38). |
| Precompiled mode for CSP-restricted browsers, documented | **#4** | `dbcert -esm` and `moduleSource`, byte-identical; checked in Chromium under `script-src 'self'` (D38). `dbcert.js` now defines one browser global, `dbcert`. |
| NULL results | **#5** | A computed NULL came back as `true`, `0` or `""`; fixed (D39). |
| DATA-MODEL.md: marshalling and the exact SQL subset | **#6** | Grammar, canonical subset, rejections, differences from standard SQL; 52 checks in `tests/test_data_model.js` (D40). |

### Phase 3 numbers

| Measurement | Value |
|---|---|
| Runtime checks (`test_queryExec.js`) | 25 of 25 |
| Native unit tests | 85 of 85 |
| Golden cases, now also run with `-esm` | 8 of 8, results unchanged |
| JavaScript build vs golden files | 85 of 85 |
| Interface checks (`test_dbcert_js.js`) | 16 of 16 |
| Data-model checks (`test_data_model.js`) | 52 of 52 |
| `.v` files touched | 0 |
| `Admitted` / `admit.` | 0 / 0 |

## Port to Rocq 9.3 — done

Rocq 9.3.1 with rocq-stdlib 9.2.0, OCaml 4.14.2 (Rocq 9.3 needs 4.14),
dune 3.25, js_of_ocaml 6.5.0 (DECISIONS D54).

| Repository | Status | Notes |
|---|---|---|
| JsAst v4.0.0 | builds unchanged | no upper bound on Rocq; stays pinned to `querycert/jsast#v4.0.0` |
| Q*cert | merged, mandel/qcert#6 | `Utils/IntuitionCompat.v` restores Rocq 9.0's `intuition` solver (about 380 of 2582 calls need its `auto with *` fallback); two proof scripts after `dependent induction`; all 461 files |
| SQLFormalSemantics `next-with-floats` | merged, mandel/SQLFormalSemantics#4 | its own `IntuitionCompat.v`; hints by reference; two doubled `Proof`; all 43 files |
| SQLFormalSemantics `next` | merged, mandel/SQLFormalSemantics#5 | the same commit |
| SQLToNRACert | merged, mandel/sqltonracert#5 | no Coq change; the plugin's `Evd.univ_entry ~poly` takes a `PolyFlags.t` |
| dbcert | merged, mandel/dbcert#17 | no change to `src/theories`; opam bounds, CI on OCaml 4.14.2. Every suite passes against the merged fork branches, with the same golden files |

Q*cert's WebAssembly backend (`coq-qcert-wasm`) cannot be installed with
Rocq 9.3: its `wasm` 1.0.1 needs OCaml < 4.13.

## OCaml 5 — done

The user asked whether OCaml 5.3 or later can be used. It can: on OCaml
5.5.2 (the latest release) with Rocq 9.3.1, the whole chain installs
through opam and every dbcert suite passes with the same counts and
golden files as on 4.14.2 (DECISIONS D59).

| Repository | Status | Notes |
|---|---|---|
| Q*cert | merged, mandel/qcert#7 | drops the `< 5.0` bound on OCaml from `coq-qcert.opam`, a precaution never tested |
| SQLFormalSemantics, SQLToNRACert, JsAst | unchanged | no OCaml upper bound |
| dbcert | merged, mandel/dbcert#22 | `src/Makefile` no longer passes `-cclib -lunix`, which OCaml 5 cannot find and findlib already covers; CI and the README move to OCaml 5.5.2 |

## Port to Rocq 9.0 — done

| Step | Status | Notes |
|---|---|---|
| Modern toolchain | **done** | OCaml 4.14.1, dune 3.14, findlib 1.9.6, zarith 1.13, menhir 20231231, js_of_ocaml 5.6.0, all from Ubuntu packages (DECISIONS D11). |
| Rocq 9.0.0 | **done** | Built from the GitHub release tarball into `/opt/rocq90`, with the separately packaged standard library from `rocq-prover/stdlib` at V9.0.0. |
| JsAst | **done** | v4.0.0 already targets Rocq 9 upstream. Builds and installs unchanged, which validates the toolchain. |
| Q*cert (Coq) | **459 of 459 modules** | Complete. Extraction runs, emitting 259 OCaml modules (DECISIONS D18). |
| Q*cert (OCaml) | **done** | `dune build -p coq-qcert` completes with zero errors; `qcert_lib` and the three findlib packages are installed (DECISIONS D21). |
| SQLFormalSemantics | **42 of 42 modules** | `with-floats` ported directly from 8.11, floats kept (DECISIONS D22). Installed under `user-contrib/SQLFS`. `upstream/sqlformalsemantics-rocq9.patch`. |
| SQLToNRACert | **25 of 25 modules** | Plugin ported (D23); loads and parses SQL inside Rocq 9. Clean build 162 s. Installed under `user-contrib/SQLToNRACert` plus findlib `plugins_datacert` (the archive now installs there too, so dbcert can link it). `upstream/sqltonracert-rocq9.patch`. |
| dbcert | **done** | Both `.v` files compile, extraction has no unrealized axiom, the binary links, `make test` passes: 85 of 85 unit checks, 8 of 8 golden cases, every `.out` and `.run` unchanged (DECISIONS D25–D28). One notation changed to follow Q*cert master's `query` signature, which is **awaiting the user's sign-off** (D25). |

### Measured so far

| Measurement | Value |
|---|---|
| | Q*cert | SQLFormalSemantics | SQLToNRACert |
|---|---|---|---|
| Modules compiling under Rocq 9.0 | 459 / 459 | 42 / 42 | 25 / 25 |
| Files changed by the port patch | 61 (+68 / −115) | 29 (+977 / −836) | 13 (+407 / −246) |
| Statement differences (`check-statements.py`) | 0 | 0 | 0 |
| `Admitted` / `admit` introduced | 0 / 0 | 0 / 0 | 0 / 0 |

### dbcert after the port

| Measurement | Coq 8.11 / Q*cert v2.1.1 | Rocq 9.0 / Q*cert master |
|---|---|---|
| Extracted OCaml (`sql_query_to_js.ml`) | 80 905 lines, 5.1 MB | 113 859 lines, 7.0 MB |
| `dbcert` native binary | 24 MB | 50 MB |
| Unit checks (`test_compile_sql`) | 85 / 85 | 85 / 85 |
| Golden cases | 8 / 8 | 8 / 8; 70 `.js` regenerated, 0 `.out` and 0 `.run` changed |
| Executed queries returning the recorded result | 20 / 20 | 20 / 20 |
| Literal `max_int` (4611686018427387903) | compiles | compiles in 73 ms (D26) |
| Statement guard | — | 2 differences, neither a lemma: extraction directives and the `query_imp` notation (D-A4) |
| `Admitted` / `admit` | 0 / 0 | 0 / 0 |

Q*cert also extracts its 259 OCaml modules and `dune build -p coq-qcert`
completes. The 13 Q*cert proof scripts touched are listed by file, line
and reason in `upstream/README.md`, as are the SQLFS and SQLToNRACert
changes. The statement guard now has a self-test,
`upstream/test_check_statements.py`, 10 of 10 passing (DECISIONS D24).

## Rebuilding after a container replacement

The container has been replaced twice; `/opt`, the clones and every
hand-installed package go with it (DECISIONS D20). To get back to where
this left off:

1. apt: `ocaml ocaml-findlib ocaml-dune ocamlbuild libzarith-ocaml-dev
   menhir libcalendar-ocaml-dev libbase64-ocaml-dev liburi-ocaml-dev
   libre-ocaml-dev m4 pkg-config libgmp-dev` (about two minutes).
2. `wasm` 1.0.1 and the AssemblyScript artifact, per DECISIONS D19,
   including the `OCAMLPATH` that dune needs (about five minutes).
3. Rocq 9.0.0 and its separately packaged standard library, per
   DECISIONS D11 (one to two hours).
4. JsAst v4.0.0, then `mandel/qcert` branch `next` (upstream `e112de6d`
   plus the Rocq 9 port, the JavaScript runtime library and the opam
   update), then `make -j4 qcert-coq` and `make qcert-ocaml-extract`
   (about an hour).
5. `OCAMLPATH=/usr/local/lib/ocaml/4.14.1 dune build -p coq-qcert`, then
   `make install-coqdev` and `dune install --prefix /opt/rocq90 coq-qcert`
   (D21, D30).
6. `mandel/SQLFormalSemantics` branch `next-with-floats`, then `make -C src`
   and `make -C src install`. (Its `next` branch is the port of the
   no-floats `master`, which dbcert does not use.)
7. `mandel/sqltonracert` branch `next`, then `make -C src` and
   `make -C src install` (162 s from clean; remove any older
   `plugins_datacert` findlib install first, D23).
   This also installs `plugins_datacert.frontend`, which dbcert links
   (D33).
8. dbcert, `mandel/dbcert` branch `next`: `make -C src`, then
   `make -C src test`. With a Q*cert that lacks the JavaScript runtime
   library, use `make -C src QCERT=<the Q*cert source tree>` (D30).
   For the JavaScript build, `apt-get install js-of-ocaml`, then
   `make -C src js` and `make -C src test-js` (D35).

The `upstream/*.patch` files record the same changes against the
original upstream commits, for proposing them upstream; with the `next`
branches above they are not needed to rebuild.

Steps 6 to 8 need `PATH` to start with `/opt/rocq90/bin` and the same
`OCAMLPATH` as step 5 with `/opt/rocq90/lib` in front.

All five steps have been run from a bare container and the whole chain
reproduces: 459 of 459 Coq modules, 259 extracted OCaml modules, then
`dune build -p coq-qcert` with zero errors. Steps 1 and 2 are now the
setup script of the `dbcert-rocq9` environment, so a session started on
that environment begins at step 3.

## Open items

* **Answered:** proof scripts may be changed, statements may not
  (2026-09-22). Enforced by `upstream/check-statements.py`, which reports
  0 statement differences (DECISIONS D14).
* **Resolved by the port, revisit if you prefer otherwise:** float
  support survives. I ported the float branches directly rather than
  starting from the no-float `parser+8.15` (DECISIONS D22).
* **Where the work lives (2026-12-16).** In all four `mandel/` repositories
  the upstream branches are untouched copies of upstream, and the work is
  on `next`, the default branch: `mandel/qcert` `next`,
  `mandel/SQLFormalSemantics` `next-with-floats` (the port dbcert uses) and
  `next` (the no-floats port of `master`), `mandel/sqltonracert` `next`,
  and `mandel/dbcert` `next`. The PRs into the upstream copies
  (SQLFormalSemantics#1, sqltonracert#1, dbcert#1 and #2) were closed
  unmerged on purpose; their content is on `next`, the NULL fix as
  `6622431`. mandel/qcert#2 and #3 were merged into what is now `next`.
* **SQLFormalSemantics `next` checked (2026-12-16).** The no-floats port
  builds on Rocq 9.0.0: `make -j4 -C src` compiles 42 of 42 modules in
  76 s with no errors, only deprecation warnings. Against upstream
  `master` the statement guard reports 0 statement differences (4
  import-only files, 2 Ltac bodies), and both have 0 `Admitted`/`admit`.
  It needs neither Q*cert nor JsAst. Not installed here, since it would
  replace the with-floats SQLFS that dbcert builds against.
* **Answered 2026-12-14** (DECISIONS D29): the `query_imp` notation and
  the four extraction realizers are approved; README and opam now pin the
  `mandel` forks (D31); the JavaScript runtime is upstreamed as a Q*cert
  library (D30); the `queryExec.js` NULL bug gets its own PR (D32).
* **Generated code grows exponentially with expression size** (D36):
  `a + a + … + a` with 10 terms gives 13 MB of JavaScript, a `WHERE` with
  five `AND`ed conditions 6.5 MB, in both builds. It looks like a
  duplicated sub-expression in the verified translation, so fixing it
  means changing the core; it needs your call before anyone starts.
* ~~The native command line dies with an uncaught exception on an integer
  literal beyond 2^62−1, and the JavaScript build reports a literal beyond
  2^31−1 only as `int_of_string` (D35).~~ Done in Phase 4: a lexing error
  naming the literal and its position, in both builds (D44).
* The `dbcert-rocq9` environment's setup script does not install
  js_of_ocaml yet (`apt-get install js-of-ocaml`).
* ~~**For Phase 4, from Phase 3** (DATA-MODEL.md, D37, D39, D40): replace
  the "not translatable" and "ill formed" messages, which print SQL
  algebra, with ones naming the construct.~~ Done: rejecting the silent
  constructs, D41; result column names, D42; typed NULLs and checked
  rows, in the library, D43; the messages, D44.
* **To do later, user's decision: move `sql_check` into Rocq** (D41).
  It stays in OCaml for now. The plan:
  - a `check` on the SQLCoq query in a new file of `src/theories`,
    extracted and called before `sql_query_to_js`, leaving every existing
    definition and lemma unchanged;
  - soundness: an accepted query has no atom translated through a
    fallback branch of `predicate_to_nraenv_bin` (`TnullFN.v`) or of the
    term translations (`TnullFTN.v`, `TnullATN.v`);
  - completeness: a rejected query has such an atom, stated against an
    explicit spec that allows NULL literals (`a = null` already uses the
    fallback and agrees with SQL);
  - equal sorts on both sides of set operations.

  `TnullFN.v`'s unfinished `well_typed_predicate` is the natural
  upstream home for the predicate part. The `t_a`/`t.a` naming check is
  to be replaced by a fix to `toCoq.ml` (next item) rather than proved.
* **Upstream candidate (SQLToNRACert front end)**: `ToCoq` names the
  columns of the right-hand side of a set operation, and the values left
  of `in`, with `string_of_attribute_name` (`t_a`), where the qualified
  columns of the other side reach the compiler as `t.a`. dbcert now
  rejects those queries (D41); fixing `toCoq.ml` would make them work.
  The same renaming makes a subquery's column without `as` unreachable
  (`select a from (select a from t) q`); dbcert explains it and gives the
  workaround (D44). The fix belongs in the same place.
* ~~The opam files of all four repositories are written but not exercised
  with opam (D1, D31).~~ Exercised: the chain installs from the pins on a
  clean switch, and CI does it on every pull request (D53).
* `src/Makefile` has no OCaml dependency tracking, so after a change to the
  extraction you need `make -C src/extraction clean` (pre-existing).
* ~~The environment cannot run opam (DECISIONS D1), so Phase 5's GitHub
  Actions work will have to be written against opam without being
  exercised end to end here.~~ The session moved to an environment that
  reaches opam.ocaml.org, and the workflow was dry-run (D53).
* ~~**Optional:** CI on OCaml 4.14.1, like the development toolchain, now
  that Q\*cert no longer needs `wasm` 1.0.1 (D53).~~ CI is on OCaml 4.14.2
  with the Rocq 9.3 port (D54).
* **Later:** Q*cert's WebAssembly backend on `wasm` 2.x, so that it can be
  installed with Rocq 9.3 (D54). dbcert does not use it.
* **Optional, user's call:** wiring up `rocq-mcp-evolve` as an MCP server
  would speed up the proof work that is left. It needs Rocq 9.1.1 and a
  client-side `mcpServers` entry, neither of which can be done from
  inside a session (DECISIONS D16).

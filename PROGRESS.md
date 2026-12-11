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

## Phase 2 — deferred: port to current Rocq first

The user reversed the toolchain decision on 2026-09-21 (DECISIONS D10).
The js_of_ocaml work waits until the chain builds on current Rocq.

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
| Files changed by the port patch | 61 (+68 / −115) | 28 (+972 / −833) | 12 (+401 / −242) |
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
4. JsAst v4.0.0, then `querycert/qcert` at `e112de6d` with
   `upstream/qcert-rocq9-wip.patch` applied, then `make -j4 qcert-coq`
   and `make qcert-ocaml-extract` (about an hour).
5. `OCAMLPATH=/usr/local/lib/ocaml/4.14.1 dune build -p coq-qcert`.
6. SQLFormalSemantics `with-floats` @ ed00030 with
   `upstream/sqlformalsemantics-rocq9.patch`, then `make -C src` and
   `make -C src install`.
7. SQLToNRACert `main` @ 7d64ca2 with `upstream/sqltonracert-rocq9.patch`,
   then `make -C src` and `make -C src install` (162 s from clean; remove
   any older `plugins_datacert` findlib install first, D23).
8. dbcert: `make -C src QCERT=<the Q*cert source tree of step 4>`, then
   `make -C src test QCERT=…`. `QCERT` is needed for the JavaScript
   runtime (DECISIONS D25).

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
* The SQLFS and SQLToNRACert ports are pushed as `rocq9-port` on the
  `mandel/` mirrors and open as
  [mandel/SQLFormalSemantics#1](https://github.com/mandel/SQLFormalSemantics/pull/1)
  (into `with-floats`) and
  [mandel/sqltonracert#1](https://github.com/mandel/sqltonracert/pull/1)
  (into `main`).
* **Needs your sign-off:** the `query_imp` notation in
  `src/theories/ToEJson.v` changed to follow Q*cert master's `query`
  parameters (DECISIONS D25), along with four new extraction realizers in
  the trusted base (D26).
* **Your call:** `README.md` and `coq-dbcert.opam` still describe Coq
  8.11.2, Q*cert v2.1.1 and the framagit pins. Updating them means
  choosing where the Rocq 9 versions of Q*cert, SQLFS and SQLToNRACert
  are pinned from (the `mandel/` forks, or upstream once the ports land),
  and the opam file cannot be exercised here (D1).
* Building dbcert now needs a Q*cert *source tree* (`QCERT=`) for the
  JavaScript runtime, which master no longer installs. The clean fix is
  upstream: Q*cert installing its runtime again (D25).
* Pre-existing glue bug, not fixed: `queryExec.js` reads `false`, `0` and
  `""` as NULL (D27).
* `src/Makefile` has no OCaml dependency tracking, so after a change to the
  extraction you need `make -C src/extraction clean` (pre-existing).
* The environment cannot run opam (DECISIONS D1), so Phase 5's GitHub
  Actions work will have to be written against opam without being
  exercised end to end here.
* **Optional, user's call:** wiring up `rocq-mcp-evolve` as an MCP server
  would speed up the proof work that is left. It needs Rocq 9.1.1 and a
  client-side `mcpServers` entry, neither of which can be done from
  inside a session (DECISIONS D16).

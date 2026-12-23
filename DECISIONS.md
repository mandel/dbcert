# DECISIONS.md — why things are the way they are

Entries are numbered and never rewritten; a later entry supersedes an earlier
one explicitly. Each phase ends with a proof-obligation audit (D-A entries).

## Phase 0 — Baseline

### D1. Network policy, and how the sources were obtained

Observed on 2026-09-18 and re-checked on 2026-09-19 from the remote session:

| Host / method | Needed for | Reachable |
|---|---|---|
| `git clone` from `github.com` | all repositories | yes |
| `github.com/.../releases/download/...` | Coq 8.11.2, dune | yes |
| `raw.githubusercontent.com` | opam metadata | yes |
| `github.com/.../archive/*.tar.gz`, `codeload.github.com` | most opam source tarballs | **no** (403) |
| `framagit.org` | SQLFormalSemantics, SQLToNRACert | **no** |
| `opam.ocaml.org`, `coq.inria.fr/opam/released` | opam repositories and source cache | **no** |
| `download.camlcity.org`, `gitlab.inria.fr`, `erratique.ch` | ocamlfind, menhir, misc OCaml deps | **no** |
| `archive.ubuntu.com` | apt | yes |
| `registry.npmjs.org` | Node deps | yes |
| Docker daemon | `src/dbcert.docker` route | **no** (client present, no daemon) |

Resolution: the user published GitHub mirrors of the two FormalData
repositories, `mandel/sqlformalsemantics` and `mandel/sqltonracert`, which
this session reads instead of framagit. Branch `with-floats` @ ed00030 and
branch `main` @ 7d64ca2 respectively, matching the `pin-depends` in
`coq-dbcert.opam`.

opam itself remains unusable here, because package *sources* live on the
blocked hosts. The baseline is therefore built from source without opam
(D5). This is a property of this environment only; the README's opam
instructions are untouched and remain the supported route.

### D2. Number representation in the extracted compiler

From `src/extraction/SQLJSExtraction.v` and
`qcert/compiler/core/Extraction/ExtrOcamlFloatNatIntZInt.v`, and confirmed
by reading the generated `src/extraction/sql_query_to_js.mli` after a real
build:

* `nat` → OCaml `int` (`ExtrOcamlNatInt`), `Z` → OCaml `int`
  (`ExtrOcamlZInt`), Coq primitive floats → OCaml `float`, strings →
  `char list` (`ExtrOcamlString`). The generated interface has
  `Value_Z of int option` and `Dnat of int`. **Zarith is not used
  anywhere on the path**, and the extracted module references neither
  `Unix` nor `Str` (0 occurrences in 80 905 lines / 5.1 MB of generated
  OCaml).
* Consequence for js_of_ocaml: OCaml `int` is 32-bit there, against 63-bit
  in the native build, while the JavaScript runtime stores integers as
  `{ $nat: <JS number> }`, i.e. exact to 53 bits. So three different
  integer widths meet on this path. Phase 2's byte-identical check must
  include queries with large integer literals, and the library should
  reject literals outside the representable range rather than wrap
  silently. This goes in DATA-MODEL.md.
* Floats are native IEEE doubles on both sides. The float axioms are
  discussed in D-A0.
* Good news for Phase 2: with no Zarith, no `Unix` and no `Str` in the
  extracted code, the js_of_ocaml build does not need Zarith stubs. The
  remaining unknowns are the hand-written glue (`sql_compiler.ml`, the
  SQLToNRACert front end) and `qcert_lib`, which does pull `Unix` in
  `compiler/lib/java_service.ml`.

### D3. The SQL front end is packaged as a Coq plugin, but is separable

`src/Makefile` links `plugins_datacert.cmxa` together with Coq's own OCaml
libraries (`kernel`, `vernac`, `stm`, `toplevel`, ...). Reading the sources
(D1 made them available) shows this is a packaging artefact, not a real
dependency.

`sqltonracert/src/plugins/plugins_datacert.mlpack` packs thirteen modules.
Grepping every one of them for Coq's OCaml API gives:

| Module | Coq API uses |
|---|---|
| `Utils`, `Basics`, `Sqlcontext`, `Coq_sql_algebra` | 0 |
| `Sql_ast`, `Sql_parser`, `Sql_lexer`, `ToCoq`, `Sqlparser` | 0 |
| `Sqlparser_coq` | 0 directly, but calls `Utils_coq` |
| `Utils_coq` | 9 (`Coqlib.lib_ref`, `UnivGen`, term construction) |
| `G_sql_parser` | 3 (`DECLARE PLUGIN`, `VERNAC COMMAND EXTEND`, `Stdarg`) |

The modules dbcert consumes — `Sql_ast`, `Sql_parser`, `Sql_lexer`, `ToCoq`
and their dependencies `Utils`, `Basics`, `Sqlcontext`, `Coq_sql_algebra` —
form a closed subgraph that never touches Coq. `Utils_coq`, `Sqlparser_coq`
and `G_sql_parser` exist only to serve the `Parse_sql` vernacular command,
which is used by `plugins/sql_parser/Test.v` and by nothing dbcert does.

Consequence for Phase 1 and 2: the upstream change is to build the
Coq-free subgraph as an ordinary findlib library (say `sqlcoq_frontend`)
and keep the plugin as a thin layer on top that depends on it. That is a
`dune`/`_CoqProject` change plus a `.mlpack` split, with no change to any
`.v` file and no proof touched. dbcert then links the plain library, drops
`CCMX`/`COQLIB` from `src/Makefile`, and becomes buildable with
js_of_ocaml. This is the first upstream patch to propose (to SQLToNRACert),
and it is small enough to be reviewed on its own.

Fallback if upstream prefers not to split: dbcert can carry its own
`dune` stanza that compiles the same eight source files from the
SQLToNRACert checkout. That duplicates build rules, not code, and was not
chosen because it makes dbcert depend on upstream's file layout.

### D4. Toolchain: Option A chosen

Two options were put to the user at the end of the first Phase 0 pass:

**Option A** — keep the legacy toolchain (OCaml 4.09.1, Coq 8.11.2,
coq-jsast 2.0.0, coq-qcert v2.1.1, SQLFS `with-floats`, SQLToNRACert
`main`) for extraction, and add js_of_ocaml on the OCaml side first.
js_of_ocaml 6.0.x still accepts OCaml 4.08–4.14.2, and Q*cert v2.1.1
already builds `bin/qcertJS.js` with js_of_ocaml
(`compiler/libJS/dune`), so the extracted code is known to compile to
JavaScript. No proof is touched. `wasm_of_ocaml` needs OCaml ≥ 4.14 and is
therefore out of reach under this option; Phase 2 will evaluate it on
paper only.

**Option B** — port everything to current Rocq first. JsAst is already
there (v4.0.0, `rocq-jsast`), Q*cert stopped at Coq 8.16 in 2023 (153 k
lines, 0 `Admitted`; estimate 2–4 person-weeks), and SQLFormalSemantics
(43 k lines) and SQLToNRACert (22 k lines) are both pinned to 8.11.2, the
latter carrying a Coq plugin written against Coq 8.11's OCaml API, the
most version-fragile kind of artefact. Three upstream ports would have to
land before any end-to-end test.

**Decision (user, 2026-09-19): Option A.**

Noted for later: `mandel/sqlformalsemantics` carries a `parser+8.15`
branch, so some newer-Coq work on SQLFS exists upstream. That is
information for a future Option B effort, not for this one.

### D5. The Phase 0 baseline is built from source, without opam

opam cannot fetch package sources in this environment (D1), so the
toolchain was built by hand into the prefix `/opt/ocaml409`, laid out like
an opam switch (findlib `destdir` = `/opt/ocaml409/lib`, Coq at
`/opt/ocaml409/lib/coq`) so that dbcert's `-I +../coq-qcert` and
`-I +../coq/...` paths in `src/Makefile` resolve unchanged.

| Component | Version | Source |
|---|---|---|
| OCaml | 4.09.1 | `git clone github.com/ocaml/ocaml` tag `4.09.1` |
| findlib | 1.8.1 | `git clone github.com/ocaml/ocamlfind` tag `findlib-1.8.1` |
| num | 1.4 | `git clone github.com/ocaml/num` tag `v1.4` |
| dune | 2.9.1 | GitHub release asset |
| menhir | 20200211 | `git clone github.com/LexiFi/menhir` tag `20200211` (mirror; `gitlab.inria.fr` is blocked) |
| re | 1.9.0 | `git clone github.com/ocaml/ocaml-re` |
| stringext | master @ 356bab1 | `git clone github.com/rgrinberg/stringext` |
| base64 | v3.5.1 | `git clone github.com/mirage/ocaml-base64` |
| calendar | 3.0.0 | `git clone github.com/ocaml-community/calendar` tag `v3.0.0` |
| sexplib0 | v0.13.0 | `git clone github.com/janestreet/sexplib0` |
| uri | v3.1.0 | `git clone github.com/mirage/ocaml-uri` |
| Coq | 8.11.2 | GitHub release asset `coq-8.11.2.tar.gz` |

Three deviations, all recorded because they affect reproducibility:

1. **OCaml 4.09.1 needs a patch on this host.** glibc 2.39 makes
   `SIGSTKSZ` non-constant, so `runtime/signals_nat.c` fails to compile
   (`variably modified 'sig_alt_stack' at file scope`). Applied upstream
   commit `8eed2e441222588dc385a98ae8bd6f5820eb0223`, "Dynamically allocate
   the alternate signal stack", which is exactly the `alt-signal-stack.patch`
   that the `ocaml-base-compiler.4.09.1` opam package applies for this
   reason. Four runtime files, 72 insertions. This is the standard build,
   not a modification of the compiler's behaviour.
2. **uri 3.1.0 rather than whatever opam resolved in 2021.** `coq-qcert`
   constrains `uri` without a version. uri 3.x keeps `Uri.pct_encode` and
   `Uri.pct_decode`, the only two functions Q*cert uses
   (`compiler/extraction/uri_component.ml`), and unlike uri 2.2.1 it does
   not need `ppx_sexp_conv` at build time, nor `angstrom` as uri 4.x does.
   Same for `base64` 3.5.1, chosen over 3.4.0 because 3.4.0 needs
   `dune-configurator`, which needs `csexp`.
3. **`stringext` built from master with its `examples/` directory
   removed**, because that directory carries `(lang dune 3.14)` which
   dune 2.9.1 refuses. The library itself is untouched. The last tagged
   release in that repository, v1.4.3, predates its move to dune.

None of this touches a `.v` file, a proof, or any upstream repository's
checked-out content beyond the OCaml compiler patch above.

One extra findlib package was needed that no opam file mentions: `seq`,
the compatibility shim that `re`'s META requires even though OCaml 4.09
has `Seq` in its standard library. Built from `github.com/c-cube/seq`.

The recipe, for the record:

```sh
# OCaml 4.09.1 into an opam-shaped prefix
git clone --depth 1 --branch 4.09.1 https://github.com/ocaml/ocaml
cd ocaml && ./configure --prefix=/opt/ocaml409
git fetch --depth 2 origin 8eed2e441222588dc385a98ae8bd6f5820eb0223
git show 8eed2e44 -- runtime/fail_nat.c runtime/signals_nat.c \
    runtime/startup_nat.c runtime/sys.c | git apply
make -j4 world.opt && make install

# findlib, with destdir laid out like an opam switch
./configure -sitelib /opt/ocaml409/lib   # then fix etc/findlib.conf:
#   destdir="/opt/ocaml409/lib"  path="/opt/ocaml409/lib"

# then, in order: num, dune, re, seq, stringext, base64, calendar,
# sexplib0, uri, menhir  (dune build -p <pkg> && dune install --prefix)

# Coq 8.11.2 from its GitHub release asset
./configure -prefix /opt/ocaml409 -libdir /opt/ocaml409/lib/coq \
    -native-compiler no && make -j4 world && make install

# the Coq libraries, in dependency order
jsast@v2.0.0:  make && make install
qcert@v2.1.1:  make configure && make -j4 coq-qcert \
               && dune build -p coq-qcert && make install-coqdev \
               && dune install --prefix /opt/ocaml409 coq-qcert
sqlformalsemantics@with-floats: make -j4 && make install
sqltonracert@main:              make -j4 && make install
dbcert:                         make
```

### D6. What the golden files record, and why not the linked output

`src/tests/run-golden.sh` compiles every query in the corpus and runs the
ones that have a database, then either checks the result against
`src/tests/golden/` or refreshes it with `-u`. Per query file it stores:

* `<case>.out` — the compiler's stdout, with the output directory
  stripped so the files are path-independent.
* `<case>.js`, `<case>_1.js`, ... — the generated JavaScript **without**
  the linked runtime. The runtime is Q*cert's, it is versioned separately,
  and linking it would make every golden file churn whenever Q*cert's
  runtime changes. What Phases 1 and 2 must reproduce byte for byte is the
  compiler's own output, which is exactly this.
* `<case>.run` — one line per query with the JSON that `dbcertRun.js`
  prints, produced from a separate `-link` pass.

Baseline results on the pinned toolchain (D5):

| Corpus | Queries | Compiled | Notes |
|---|---|---|---|
| `tests/simple/org1..5.sql` | 5 | 5 | results match the README example |
| `tests/null/queries_null.sql` | 4 | 4 | all four match the "Got" lines recorded in the file |
| `tests/nested/queries_nested.sql` | 11 | 11 | all eleven match the "Got" lines recorded in the file |
| `tests/unit.sql` | 58 | 54 | the 4 failures are exactly the ones the file documents as unsupported |

The four `unit.sql` failures are three `Not_translatable_sqlalg` (GROUP BY
on an expression that is not an attribute) and one
`Not_well_formed_sqlalg` (`IN` with the same alias on both sides). They are
expected, and the golden files pin that behaviour so a regression would
show up.

`src/tests/.gitignore` ignored `*.js`, which would have excluded the
generated golden JavaScript, so it gained a `!golden/*.js` exception.

### D-A0. Proof-obligation audit at the end of Phase 0

Counted with `grep -rn` over every `.v` file in each repository.

| Repository | `Admitted` | `admit.` | Axioms |
|---|---|---|---|
| dbcert `src/theories`, `src/extraction` | 0 | 0 | 1: `FAAC` in `src/theories/ToEJson.v` |
| SQLFormalSemantics `with-floats` (42 files, 43 469 lines) | 0 | 0 | 0 |
| SQLToNRACert `main` (25 files, 22 317 lines) | 0 | 0 | 3, all in `src/jsql/aux/AxiomFloat.v` |
| Q*cert v2.1.1 `compiler/core` (449 files, 153 205 lines) | 0 | 0 | optimizer-logger axioms in `Compiler/Component/LoggerComponent.v`, realised at extraction |
| Q*cert `master` | 0 | 0 | same |
| JsAst v2.0.0 | — | — | definitions only, no proofs |

The float axioms deserve to be named precisely, because they are the
substantive assumption in the trusted computing base:

* `float_max_assoc`, `float_max_comm`, `float_of_int_pos`
  (`AxiomFloat.v`). The authors state these are **true** but unprovable in
  Coq because `float_max` and `float_of_int` are only realised at
  extraction.
* Record `float_add_assoc_comm` (`AxiomFloat.v`), assuming float addition
  is associative and commutative. The authors state plainly that this is
  **false** for IEEE arithmetic. dbcert instantiates it as
  `Axiom FAAC` in `src/theories/ToEJson.v`. Its use is confined to the
  correctness of the `sum` and `avg` aggregates on floats; the compiler's
  own correctness and every other aggregate, function and predicate do not
  depend on it.

This is what the README's trusted-computing-base section must say
(Phase 6). No proof was modified in Phase 0.

## Phase 1 — The compiler as a pure OCaml function

### D7. Shape of the library API

`src/extraction/dbcert_lib.mli` exposes the compiler as three things:

```ocaml
val compile_sql  : ?optim:bool -> string -> (string, error) result
val compile_all  : ?optim:bool -> ?debug:bool -> string
                   -> (query_result list, error) result
val runtime      : string
val module_exports : string
```

Decisions behind that shape:

* **SQL text in, JavaScript text out, and nothing else.** No schema
  argument. A query is typed against the CREATE TABLE statements that
  precede it in the same string, exactly as in a file handed to the
  command line interface. The JavaScript library of Phase 4 already holds
  a table registry, so it can render the declarations it needs and
  prepend them. Keeping the OCaml boundary to strings is also what makes
  `Js.export` trivial in Phase 2.
* **`compile_all` as well as `compile_sql`**, because a file with several
  queries is the case the command line interface has always handled, and
  because it is the only way to keep that interface a thin wrapper
  without duplicating the statement loop.
* **The outer `result` fails only on lexing and syntax errors.** Those
  leave no position to carry on from. A query that parses but does not
  compile appears in the list with its own error, so one bad query does
  not hide the rest. This is a small improvement on the old behaviour,
  where a `Failure` from the typing pass escaped the loop and killed the
  process.
* **The error type mirrors `ToEJson.v`'s `result` constructor for
  constructor** (`Not_weak_well_formed_sqlcoq`, `Not_translatable_sqlalg`,
  and so on), with parsing and arity errors added around it. A reviewer
  can line the two types up side by side.
* **`optim` defaults to `false`**, which is the setting
  `sql_query_to_imp_no_opt_is_sound` covers. The command line interface
  keeps its `-optim` flag, so nothing changes for existing users, but a
  caller of the library gets the verified path unless it asks otherwise.

### D8. What had to change to remove the I/O

* The pretty-printers in `src/extraction/sql_compiler.ml` wrote to an
  `out_channel` through `Printf.fprintf`. They now write to a `Buffer.t`
  through `Printf.bprintf`, with `string_of_query` and `string_of_nra` on
  top. Mechanical, 167 call sites, no change in what they print.
* `ToCoq.tables` and `ToCoq.indices` are global hash tables in the front
  end. `compile_all` resets them on entry, so a compilation depends only
  on its argument. There is a test for this: compiling A, then B, then A
  again must give the same answer both times for A. Without the reset the
  second A sees B's schema.
* `src/extraction/dbcert.ml` keeps `Arg.parse`, reading the input file and
  writing the outputs, and does nothing else. Grepping the two library
  sources for `open_in`, `open_out`, `Sys.`, `Unix.`, `Printf.printf`,
  `print_string`, `stdout`, `stderr`, `Filename.` and `Arg.` returns
  nothing.

The command line interface's output is unchanged: the golden files from
Phase 0 pass byte for byte after the refactoring, which is what they were
written for.

Still to clear before Phase 2, and not part of this phase: the link line
in `src/Makefile` still names Coq's OCaml libraries, because the front end
is packed into the Coq plugin (D3). The extracted compiler itself needs
none of them.

### D9. The unit tests

`src/tests/test_compile_sql.ml`, built by `make test_compile_sql` and run
together with the golden-file harness by `make test`. 85 checks:

* every query of the Phase 0 corpus compiled through `compile_all` and
  compared byte for byte with the golden file the command line interface
  produced, so the two cannot drift apart;
* the four queries `tests/unit.sql` documents as unsupported, each
  checked to fail with the error it is supposed to fail with, by index;
* `compile_sql`'s arity rules, and that it reports a syntax error rather
  than raising;
* repeatability across calls, which is the regression test for the global
  schema described in D8;
* integer literals at and beyond `max_int`. The upper bound follows the
  host, 2^62-1 natively and 2^30-1 under js_of_ocaml, so Phase 2 must run
  this again. What the test pins is that a literal too large is
  **refused**, not silently wrapped: the front end's `int_of_string`
  raises, and the error surfaces as a normal compilation error.

The old `make test` target, which compiled one query and ran it under
Node, is subsumed by `./tests/run-golden.sh`.

### D-A1. Proof-obligation audit at the end of Phase 1

Unchanged from D-A0. Phase 1 touched four files, all of them unverified
OCaml glue (`sql_compiler.ml`, `dbcert.ml`, the new `dbcert_lib.ml{,i}`)
plus the Makefile and a test. No `.v` file was opened, no proof was
modified, and no `Admitted` or `admit` was introduced anywhere:

| Repository | `Admitted` | `admit.` |
|---|---|---|
| dbcert | 0 | 0 |
| SQLFormalSemantics `with-floats` | 0 | 0 |
| SQLToNRACert `main` | 0 | 0 |
| Q*cert v2.1.1 | 0 | 0 |

The axioms are the same four described in D-A0.

## Phase 1.5 — Reversal: port to current Rocq first

### D10. Option B chosen after all, superseding D4

The user changed the decision on 2026-09-21: port the chain to current
Rocq first, so that the library can be built with modern tooling. This
supersedes D4. Phases 0 and 1 keep their value: the golden files, the
`compile_sql` API and the unit tests are all expressed against behaviour,
not against a Coq version, so they become the regression suite that the
port has to keep green.

Before planning the port I measured where each repository actually
stands, rather than relying on the estimate in D4. Two findings changed
the picture.

**SQLFormalSemantics is further along than `with-floats` suggests.** The
mirror carries a `parser+8.15` branch, dated 2024-12-11, whose Makefile
and README target **Coq 8.15.2**. Its opam file still says `8.11.2`,
which is why it did not show up as a port in the Phase 0 survey. It also
drops the `coq-qcert` dependency and moves the SQL parser into
SQLFormalSemantics, with `utils_coq.ml` and `basics_coq.ml` gone from the
plugin — which is the direction D3 argued for, already taken upstream.

**But that branch has no floats.** `Values.v` on `parser+8.15` contains
no float constructor at all, against 50 occurrences on `with-floats`.
The 8.15 work upstream sits on the no-floats line, matching
SQLToNRACert's own `no-floats` branch. So the newer Coq version and the
float support are, today, on different branches in both repositories.

The landscape, measured:

| Repository | Newest branch | Coq/Rocq version | Floats |
|---|---|---|---|
| JsAst | v4.0.0 (2026-02-27) | Rocq ≥ 9.0 | yes |
| Q*cert | `master` (2023-07-08) | 8.15–8.16 | yes |
| SQLFormalSemantics | `parser+8.15` (2024-12-11) | 8.15.2 | **no** |
| SQLFormalSemantics | `with-floats` (2023-10-16) | 8.11.2 | yes |
| SQLToNRACert | `main` (2023-10) | 8.11.2 | yes |
| SQLToNRACert | `no-floats` | 8.11.2 | no |
| dbcert | `main` | 8.11.2 | yes |

JsAst needs no work. Everything else has a gap, and the two FormalData
repositories have a branch-merge problem on top of a version gap.

### D11. Toolchain for the port

Installed from Ubuntu packages, which cover the whole modern stack and
saved a from-source round like D5:

| Component | Version |
|---|---|
| OCaml | 4.14.1 |
| dune | 3.14.0 |
| findlib | 1.9.6 |
| zarith | 1.13 |
| menhir | 20231231 |
| js_of_ocaml | 5.6.0 |

Rocq 9.0.0 is built from its GitHub release tarball into `/opt/rocq90`.
Its own requirements are OCaml ≥ 4.09 tested up to 4.14.1, dune ≥ 3.8,
zarith ≥ 1.11 and findlib ≥ 1.8.1, all satisfied. Note the tarball
unpacks to `coq-9.0.0/` and the package names are `rocq-runtime`,
`coq-core`, `rocq-core` and `coq`; `make dunestrap` has to run before
`dune build`.

The Phase 0 toolchain in `/opt/ocaml409` is left in place, so the
baseline and its golden files stay reproducible while the port proceeds.

### D12. Fallback if the port stalls

Recorded so it is not rediscovered under pressure. Extraction produces
plain OCaml, and the extracted module needs neither Zarith nor `Unix` nor
`Str` (D2). If one repository in the chain proves unportable in
reasonable time, the compiler can still be extracted by the old Coq and
the resulting `.ml` compiled and bundled by the modern OCaml and
js_of_ocaml. That keeps the library deliverable alive at the cost of
keeping the legacy toolchain in the build. It is not the plan, only the
escape hatch.

### D13. First measurement of the Q*cert port, and the proof-script policy

Rocq 9.0.0 is built and working: JsAst v4.0.0, which upstream already
ported, compiles and installs against it unchanged. That validates the
toolchain end to end before any porting work.

Q*cert `master` then went from **0 to 313 of 449 files** compiling under
Rocq 9.0.0. The patch and its rationale are in `upstream/`. Three kinds of
change were needed, in increasing order of how much judgement they take:

1. Imports of stdlib modules Rocq 9 removed (`Min`, `Max`, `NPeano`,
   `Zdigits`). Dead in all but one place; 32 import lines deleted and one
   lemma renamed to `Nat.max_idempotent`. No judgement at all.
2. `:>` to `::` in class fields, 36 occurrences in 14 files. This is the
   Coq 8.17 change of meaning: `:>` now declares a coercion where it used
   to declare an instance. Getting this wrong is what made
   `Utils/Lattice.v` fail with undefined evars in setoid rewriting, which
   looked like a deep problem and was a one-character migration.
3. **Proof scripts.** Two lemmas in `Utils/StringAdd.v` had bullets for
   goals that Rocq 9 now closes earlier, because `simpl; trivial` is
   stronger than it was. The redundant bullets are deleted. Both lemmas
   keep their exact statements and still end in `Qed`.

Five files still fail, listed in `upstream/README.md`, and they block the
remaining 136. Four are the same family as the `StringAdd.v` bullets and
one is a notation precedence error.

**The policy, answered.** The user settled it on 2026-09-22: proof
scripts may be changed, but no lemma, definition, theorem "or anything
like that" may be. That is the reading recorded below, and it is now
enforced mechanically rather than promised (D14).

Every proof script touched will be listed individually, per repository,
in the patch rationale under `upstream/`, so that the set stays auditable
and small.

### D14. The statement guard

A promise not to change any statement is worth little at the scale of a
port, so `upstream/check-statements.py` checks it. It reads the upstream
tree and the ported tree, strips every proof body, and diffs what is left:
every `Lemma`, `Theorem`, `Definition`, `Fixpoint`, `Inductive`, `Class`,
`Record`, `Instance`, `Notation`, `Axiom` and `Parameter`, plus the
comments.

Differences land in four buckets. Three are things a version port is
allowed to produce, and each is proved to be only that by normalising and
re-comparing rather than by being waved through:

* an import of a module the new standard library dropped;
* `:>` rewritten to `::` in a class field — checked by normalising both
  spellings to one token, so an edit to a field's name or type cannot hide
  in this bucket;
* whitespace around a notation token that Rocq 9 will not lex when it
  touches its operands — checked by normalising that token's spacing, and
  the list of such tokens is explicit rather than "any whitespace".

The fourth bucket is everything else, and it must be zero. The script
exits non-zero if it is not. Against Q*cert it currently reports 33
import-only, 14 class-field, 2 respacing, and **0 statement** differences.

This is what makes the user's rule checkable instead of aspirational: any
future port step that edits a statement, by accident or by shortcut, fails
the guard.

### D15. Q*cert port: 341 of 449, and the shape of what is left

After the fixes in `upstream/README.md`, 341 of Q*cert's 449 files compile
under Rocq 9.0.0. Four proof scripts have been touched, all of the same
kind: a tactic now closes more goals than it used to, so a bullet or a
`[t1|t2]` dispatch is left with nothing to do, and the dead line is
removed.

Progress is not monotonic in the error count. Each fix unblocks the files
that depended on it, and those reveal their own breakages, so the list of
failures turns over. It went 14 files → 2 → 1 → 5 → 5 while the compiled
count went 0 → 25 → 40 → 313 → 341.

One practical note that cost time and is worth recording: `all: idtac "X"`
is a bad way to count goals, because it prints once when there are none.
`Show.` is the reliable probe, since it says `No more goals.` or `N goals`
outright.

Two of the five remaining failures are "found no subterm matching", where
a `rewrite` no longer matches because the target term has a different
shape. Those need the goal read, not a line deleted, and they are the
first ones where the answer is not obvious from the error alone.

### D16. The Rocq MCP server suggested by the user

`github.com/LLM4Rocq/rocq-mcp-evolve` is an MCP tool layer for driving
Rocq interactively, with a persistent in-process session and rollback
instead of recompiling a file per attempt. It would genuinely suit the
work that is left, which is reading goal states and trying tactics.

It cannot be used from inside this session, for two reasons that are worth
recording so the option is not re-examined from scratch:

1. It installs through `opam pin` and wants `rocq-runtime` 9.1 or later.
   opam cannot fetch sources in this environment (D1), and the Rocq built
   here is 9.0.0, so it would need a 9.1.1 build first.
2. It is consumed as an MCP server, which the client configures; an agent
   cannot add one to its own tool set mid-session.

Wiring it up is the user's call, on the client side: one `mcpServers`
entry, `{ "rocq": { "command": "rocq-mcp-evolve" } }`, against a switch
with Rocq 9.1.1. Until then the loop here is `coqc` on one file plus the
`Show.` probe above, which is slower per attempt but has taken the port
from 0 to 341 files.

### D17. Q*cert: 457 of 459 modules, and the two lessons worth keeping

The five failures reported in D15 are fixed, along with the ones they
unblocked. Q*cert now builds 457 of the 459 modules listed in
`Makefile.coq_modules` under Rocq 9.0.0. The two that remain are
`Tests/LambdaNRATest.v` and `Tests/tDNNRCTest.v`, and the second only
fails because it imports the first.

Ten proof scripts were adjusted in total, each listed by file, line and
reason in `upstream/README.md`. No statement changed; the guard reports
zero. Beyond the goal-count family already described, three new causes
turned up, and each is the kind of thing that is obvious once seen and
expensive to rediscover:

1. **A bare `::` class field is export-local.** The old `:>` was global.
   So after the migration an instance is only active where the defining
   module is `Import`ed, not merely `Require`d. This is what broke the
   four `Compiler/Lib` functors, which could no longer infer
   `foreign_data` for `Data.data`. Writing `#[global] f :: T` restores
   the original locality exactly and fixes every consumer without
   touching any of them. Adding imports to the consumers would also have
   worked and was rejected: it spreads the change across more files and
   leaves the class semantically different from the original.

2. **`var` is a notation for `string`, and that now matters.** In
   `NNRCtoNNRCMR.v` the goal holds an `if` whose decision is
   `@equiv_dec var … output output`, while writing
   `destruct (equiv_dec output output)` elaborates at `string`. The two
   are definitionally equal but not syntactically, so the tactic silently
   destructed a fresh copy and left the goal untouched, after which
   `congruence` failed. The fix is to name the instance explicitly.

3. **Matching is stricter about eta.** In `ImpDatatoImpEJson.v` the goal
   holds `map (imp_data_expr_eval h σ) el` while `case_eq` had been given
   the eta-expanded `map (fun x => imp_data_expr_eval h σ x) el`, so the
   resulting equation no longer rewrote. Eta-reducing the `case_eq`
   argument makes them agree.

A methodological note, since it cost real time twice. When a probe
truncates a file to inspect a goal, the truncation must keep the bullet
that focuses it, and a candidate tactic must be tested **with** its
bullet. Replacing the whole `* tac.` line with `tac.` drops the focus and
produces a confident, wrong answer: the tactic appears to close goals it
never saw.

### D18. Q*cert's Coq development is fully ported; the OCaml side needs a dependency

All 459 modules listed in `Makefile.coq_modules` compile under Rocq 9.0.0,
and `make qcert-ocaml-extract` runs, emitting the 259 extracted OCaml
modules. Thirteen proof scripts were adjusted in total; the guard reports
zero statement differences.

`Tests/LambdaNRATest.v`, the file parked in D17, is done. Every failure in
it traced to one fact worth stating plainly, because it explains a whole
family of breakages in this port: **`olift f x` is definitionally the
match it abbreviates, and Rocq 9 presents goals in the reduced form where
Coq 8.16 left `olift` folded.** That single difference produced a failed
`rewrite`, a redundant `rewrite olift_some`, an unresolved record lookup
that made two identical sides look different, and a `match_case` that
split into two goals where the script addressed one. Each is written up in
`upstream/README.md`.

The next blocker is not a port problem. Q*cert `master` added a dependency
on the `wasm` library, pinned to 1.0.1 in its opam file, which `v2.1.1`
did not have; `compiler/dune` and `runtimes/assemblyscript/dune` both
require it and it is not installed here. So `dune build -p coq-qcert`,
which is what produces the `qcert_lib` that dbcert links, still needs that
library fetched, in the same from-source way as D5 and D11.

A note on probing, which cost real time in this file and is worth keeping
next to the one in D17: truncating a file to inspect a goal is only sound
if the truncation lands on a real boundary. Off-by-one on the line index
puts the probe inside the previous bullet and yields a confident, wrong
reading. Asserting on the content of the line being replaced, rather than
trusting the index, catches it immediately.

### D19. The `wasm` dependency, and the rest of Q*cert's OCaml side

Q*cert `master` needs five things that `v2.1.1` did not, and all of them are
now solved. Recorded in full because this container has been replaced twice
and the work is otherwise lost each time.

**`wasm` 1.0.1** is the WebAssembly reference interpreter from
`github.com/WebAssembly/spec`, tag `opam-1.0.1`, built out of its
`interpreter/` directory. Two things about it:

* Its opam file pins `ocaml < 4.13`, and the reason is a single warning:
  OCaml 4.14 added warning 70 (`missing-mli`), and the interpreter's
  Makefile sets `-warn-error +a-3`, so every warning is an error. The
  Makefile exposes its flags as the `FLAGS` variable, so this needs no
  edit to the upstream tree, only an override on the command line:
  `make -C interpreter FLAGS="-cflags '-w +a-4-27-42-44-45-70 -warn-error +a-3'" opt unopt install`.
  Adding `-70` suppresses the new warning and changes nothing about what
  the library does. Building OCaml 4.12 instead would have been the other
  way, and was not worth a from-source compiler build for one warning.
* It installs into findlib's `destdir`, `/usr/local/lib/ocaml/4.14.1`,
  which `ocamlfind query` finds but **dune does not**. dune needs
  `OCAMLPATH=/usr/local/lib/ocaml/4.14.1` in the environment, or it keeps
  reporting `Library "wasm" not found` even though findlib resolves it.
  That cost a wrong turn, so it is worth stating plainly.

**`runtimes/assemblyscript` needs a prebuilt `build/untouched.wasm`.** Its
dune rule is commented "not evaluated for package release (-p flag)" but is
evaluated all the same, and it copies an artifact produced by the
AssemblyScript compiler, not by dune. Generate it with `npm install` then
`npm run asbuild:untouched` in `runtimes/assemblyscript`. The pinned
`assemblyscript ^0.12.5` is from 2020 and does still run on Node 22.

**The remaining OCaml libraries all come from Ubuntu packages**:
`libcalendar-ocaml-dev`, `libbase64-ocaml-dev`, `liburi-ocaml-dev`,
`libre-ocaml-dev`, `menhir`, plus `ocaml`, `ocaml-findlib`, `ocaml-dune`,
`libzarith-ocaml-dev` and `ocamlbuild` from D11.

With all of that in place, `dune build -p coq-qcert` reports no missing
library and no failing rule. What it reports instead is thirteen
`Unbound module EnhancedCompiler` errors, which is the expected state: that
module is the *extracted* code, so the OCaml side cannot finish until the
Coq development has been built and extracted. The dependency work is done;
the toolchain rebuild is what is left.

### D20. The container is ephemeral, and what that costs

The session's container has now been replaced twice mid-project. Each time,
`/opt` (Rocq, OCaml), the upstream clones and every hand-installed package
are gone; only what is committed and pushed survives.

What this means in practice, and why the recipes in D5, D11 and D19 are
written out step by step rather than summarised: reaching the point where
`dune build -p coq-qcert` can be attempted takes about ten minutes of
package installation, and reaching the point where it can *succeed* takes
a Rocq 9.0 build plus its standard library plus 459 Coq modules, which is
a few hours of compute. The patch in `upstream/` applies cleanly to
`querycert/qcert` at `e112de6d` and is the durable artifact; everything
else is reproducible from these notes.

### D21. The Q*cert build is finished on Rocq 9

`dune build -p coq-qcert` completes with zero errors, and `make
install-coqdev` plus `dune install` put both halves in place:
`Qcert` under `user-contrib`, and the findlib packages `coq-qcert`,
`coq-qcert.runtime` and `coq-qcert.runtime.assemblyscript`. The
`qcert_lib.cmxa` that dbcert links is 827 KB.

This was done from a bare container, which is the useful part: the
`upstream/qcert-rocq9-wip.patch` in this repository applies cleanly to
`querycert/qcert` at `e112de6d` and reproduces **459 of 459 modules with
zero errors** from scratch, then extracts its 259 OCaml modules, then
builds. The port is reproducible, not a one-off state that happened to
exist in one container.

Full sequence, timings from this run:

| Step | Time |
|---|---|
| apt packages (D19) | ~2 min |
| `wasm` 1.0.1 fetch, build, install (D19) | ~3 min |
| Rocq 9.0.0 + its standard library | ~35 min |
| JsAst v4.0.0 | <1 min |
| Q*cert: 459 Coq modules | ~25 min |
| Q*cert: extraction, 259 OCaml modules | ~4 min |
| Q*cert: `dune build -p coq-qcert` | ~6 min |

Two environment details the build needs and will not discover on its own:
`OCAMLPATH` must carry both `/opt/rocq90/lib` and
`/usr/local/lib/ocaml/4.14.1` (the first for Rocq's own libraries, the
second for `wasm`, per D19), and `runtimes/assemblyscript/build/untouched.wasm`
must exist before dune runs.

The toolchain work from D19 is now saved as the setup script of a personal
environment, `dbcert-rocq9`, covering the apt packages and the `wasm`
build. A future session started on that environment skips the first two
rows of the table. Rocq itself is deliberately not in the script: it takes
over half an hour and a failing setup script blocks session start.

### D-A2. Proof-obligation audit after the Q*cert port

Unchanged in substance from D-A0 and D-A1, now measured on the rebuilt
tree: 0 `Admitted` and 0 `admit.` in Q*cert's 459 modules, and
`check-statements.py` reports 0 statement differences against
`e112de6d`. Thirteen proof scripts were adjusted; every lemma still
closes with `Qed`.

Next, and unchanged: SQLFormalSemantics and SQLToNRACert, where the
floats-versus-newer-Coq branch split described in D10 still needs a
decision.

### D22. SQLFormalSemantics and SQLToNRACert: port the float branches directly

D10 left a split open: the newer-Coq work upstream (`parser+8.15`, Coq
8.15.2) has no floats, and the float branches (`with-floats`, `main`) are
on Coq 8.11.2. Asked to port the two repositories, I ported the float
branches, the ones dbcert actually builds against, straight from 8.11 to
Rocq 9.0, and did not start from `parser+8.15`.

* dbcert needs floats: `FAAC` in `src/theories/ToEJson.v`, the float
  constructors in SQLFS `Values.v`, and SQLToNRACert's `AxiomFloat.v`.
  Starting from the no-float line would mean re-applying that work.
* The direct port turned out small: once the stdlib renames are mapped,
  SQLFS needs 28 files changed and SQLToNRACert 12, with no statement
  changes in either.
* `parser+8.15` is more than a version bump. It moves the SQL parser into
  SQLFormalSemantics and drops the Q*cert dependency, which is the
  restructuring D3 argued for. Adopting it is a design change to the
  chain, not part of a port, so it stays a separate decision.

This resolves the "does float support survive the port" item that
PROGRESS.md listed as waiting on you: it does. It is easy to revisit, since
`parser+8.15` is untouched.

### D23. SQLToNRACert's plugin on Rocq 9

The piece D3 flagged as most version-fragile turned out to need four
small changes, all listed in `upstream/README.md`: two OCaml API
adjustments in `utils_coq.ml`, `DECLARE PLUGIN` naming the findlib
package, a committed META file, and in `Plugins.v` the findlib module name
plus two `Register` lines Rocq 9's stdlib no longer provides. The
`Register` lines are the only additions to a `.v` file outside a proof
in either port. They bind names, they state nothing, and the statement
guard reports them in a bucket of their own rather than hiding them.

The plugin's Coq-free modules (`Sql_ast`, `Sql_lexer`, `Sql_parser`,
`ToCoq`, among others) needed no change at all. Those are the modules
dbcert's own code calls, though it links the whole packed
`plugins_datacert.cmxa` (D3).

One consequence for dbcert: coq_makefile 9.0.0 installs the plugin's
`.cmxa`, `.cmxs` and `.cmi` into the findlib directory
(`$(ocamlfind query plugins_datacert)`), no longer next to the `.vo` files
under `user-contrib/SQLToNRACert/plugins`, which is where dbcert's
`src/Makefile` looks (`-I +../coq/user-contrib/SQLToNRACert/plugins`).
That include path is part of porting dbcert itself.

### D24. The statement guard: interactive bodies, two new buckets, a self-test

Running the guard on SQLFS reported 3 statement differences that were
not statements:

* `Definition Onat : Oset.Rcd nat.` is proved interactively: tactics
  follow the statement with no `Proof.` and end with `Defined.` The guard
  only recognised `Proof.`-opened bodies, so it compared those tactics as
  statements. That is a false positive, never a missed change: comparing
  too much is the safe direction.
* `Sql.v` and `SqlAlgebra.v` define `Ltac sql_size_tac`, whose body is
  tactic code and carries the same renames as the proofs.

Teaching it to strip interactive bodies is the risky direction, because
a wrong stripper drops statements. So the stripping is fenced: a body is
dropped only when its closer is seen, only back to the end of a
recognised declaration, and any other vernacular command in between
(`Add Parametric Morphism`, `Hint`, an unlisted declaration form) cancels
it, so unrecognised text is compared. Ltac bodies and plugin-loading lines
(`Declare ML Module`, `Register`) each get a named bucket, printed in full,
instead of either being stripped silently or counted as statements.

`upstream/test_check_statements.py` pins this down with ten cases. One
of them changes an `Add Parametric Morphism` signature between a finished
`Definition` and a later `Qed.`; with the fence deleted, the guard passes
that change silently and the test fails, so the test really exercises it.
Re-run on Q*cert, the guard gives the same numbers as before (467 files,
33 / 14 / 3, 0 statements).

### D-A3. Proof-obligation audit after the SQLFS and SQLToNRACert ports

0 `Admitted` and 0 `admit` in SQLFormalSemantics (42 modules) and in
SQLToNRACert (25 modules), both unchanged from D-A0. The statement guard
reports 0 statement differences in both. The trusted base is unchanged:
SQLToNRACert's three float axioms and the `float_add_assoc_comm` record in
`AxiomFloat.v`, which dbcert instantiates as `FAAC`. Every changed
proof script still ends with the closer it had (`Qed` or `Defined`).


### D25. dbcert on Rocq 9: following Q*cert from v2.1.1 to master

dbcert was written against Q*cert v2.1.1. The Rocq 9 port is of Q*cert
`master` (D10), so porting dbcert is mostly following Q*cert's API across
that gap; Rocq 9 itself asked for one proof-script change. Everything is
in commit "Port dbcert to Rocq 9.0 and Q*cert master".

* **`query_imp` in `theories/ToEJson.v`, the one change outside a proof
  script.** The notation spells out all of `query`'s implicit arguments.
  In master `query` takes the ejson model *types* (`enhanced_ejson`,
  `enhanced_foreign_ejson_runtime_op`) where v2.1.1 took the *instances*
  (`enhanced_foreign_ejson`, `enhanced_foreign_ejson_runtime`), which no
  longer typecheck in that position. The notation still names the
  `query` type of the enhanced compiler, now through master's parameters.
  It is not a lemma, but it is a notation the lemmas use, so it falls under
  the user's rule on statements, and the guard reports it as a STATEMENT
  difference. **It needs the user's sign-off.** The alternative is not to
  port dbcert onto Q*cert master at all.
* **Proof script.** In `sql_query_to_imp_no_opt_is_sound`, two
  `apply contains_nulls_eq` become `exact contains_nulls_eq`. The goal
  writes `Tuple.tuple TNull` as a record projection that Rocq 9's `apply`
  no longer unfolds during unification, while `exact`'s conversion check
  does. The statement is unchanged and the lemma still ends with `Qed`.
* **Strings.** Master extracts Coq strings to native OCaml strings
  (`ExtrOcamlNativeString`), and its hand-written realizers assume that.
  dbcert's extraction does the same, so the char-list conversions in the
  glue become the identity. They keep their names
  (`coq_string_of_string`, `string_of_coq_string` in `sql_compiler.ml`)
  so every crossing of the boundary stays visible.
* **The JavaScript runtime.** Master no longer embeds the runtime in
  `qcert_lib` (v2.1.1's `Js_runtime` module), and the runtime itself
  changed along with the code generator: integers became BigInt. `src/Makefile`
  now generates `extraction/js_runtime.ml` from the four
  `qcert-runtime-*.js` files of a Q*cert source tree named by `QCERT`,
  using the same recipe v2.1.1 used. That makes a Q*cert *source tree* a
  build input, and an opam-installed Q*cert alone is no longer enough.
  The clean fix is for Q*cert to install its runtime again, which is an
  upstream request and is listed as an open item.
* **Linking.** Q*cert, the SQLToNRACert plugin and Rocq's own libraries
  are all findlib packages now, so the Makefile links them by package
  name. This also resolves D23's include path. `-thread` is needed for
  Rocq's libraries. (Since Phase 2 dbcert links no Rocq library and drops
  `-thread`, D33.)

### D26. New extraction realizers, which enlarge the trusted base

Extraction realizers are trusted: the proofs say nothing about the OCaml
that replaces a constant. The port adds four, each in
`extraction/SQLJSExtraction.v` with a comment:

| Constant | Realizer | Why |
|---|---|---|
| `PrimInt63.*` (`land`, `lsr`, `eqb`, …) | Rocq's own `ExtrOCamlInt63` (**replaced in Phase 2, D34**) | Corelib's `Z.frexp` brings primitive integers into the extracted code. Unrealized, extraction emits top-level `failwith` stubs that raise when the module *loads*, so the binary would not start. |
| `PrimFloat.frshiftexp` | kernel `Float64.frshiftexp` via `of_float` / `to_float` (**replaced in Phase 2, D34**) | Same reason. Floats extract to native `float`, hence the conversions. |
| `Digits.Z_to_string10` | `string_of_int` | Master prints integer constants as BigInt literals through it. The Coq definition goes through `nat_to_digits` and `Nat.divmod`, which are linear in the value, so `SELECT ... = 4611686018427387903` never finished (found with a gdb backtrace). Q*cert already realizes `nat_to_string10` the same way. Both produce `"0"`, the digits, or `"-"` and the digits. |
| `ImpEJsontoWasmAst.imp_ejson_to_wasm_ast` | `failwith "dbcert: the WebAssembly back end is not supported"` | Q*cert's realizer works on `Qcert_lib`'s own extracted types, which are not this extraction's types. dbcert never takes the Wasm branch, so it fails loudly instead of bridging the types unsafely (Phase 4's rule). |

The existing realizers (floats, `nat`/`Z` to native `int`, D2) are
unchanged. The generated `sql_query_to_js.ml` contains no
`AXIOM TO BE REALIZED`.

### D27. Integers at the JavaScript boundary

v2.1.1's runtime boxed integers as `{ $nat: n }` with a JS number inside;
master's runtime and code generator use BigInt. dbcert's external
encoding, as used in `db*.json`, in `.run` golden files and in what
`dbcertRun.js` prints, is `{ $nat: n }`. That encoding is a public
contract I did not want to change as a side effect of a toolchain port.
So `runtime/queryExec.js`, which is unverified glue, converts at the
boundary:

* input: `natIn` turns any object whose only key is `$nat` into a BigInt,
  recursively;
* output: `natOut` turns a BigInt back into `{ $nat: Number(n) }`, and
  **throws `RangeError`** when `n` is outside `Number`'s safe-integer
  range, rather than rounding silently.

Without the conversion, every query comparing integers returned `[]`,
because BigInt and object never compare equal, and integer results failed
with "Do not know how to serialize a BigInt". Neither was a semantic
difference to document; both were glue bugs, so the glue was fixed (Phase
5's rule). Whether the future `DBCert` API should expose BigInt directly
is a Phase 3 decision (DATA-MODEL.md).

Noticed and **not** fixed, because it predates the port: `inputRow` tests
`row[column] ? … : { $right: null }`, so `false`, `0` (as a plain number)
and `""` are read as NULL. It is a glue bug and is listed under the open
items.

### D28. The golden JavaScript, and a harness that could not fail

The `.js` golden files pin the *text* the compiler generates. They were
created for the Phase 1 refactoring, during which the compiler was not
supposed to change. Q*cert master generates different (and smaller) code,
so all 70 were regenerated in a commit of their own. The files that pin
*behaviour* are the `.out` files (compiler messages, including the
rejections) and the `.run` files (the result of executing each query on
its database). `run-golden.sh -u` regenerates all three kinds, and it left
every `.out` and every `.run` byte-identical to the Coq 8.11 versions.

Doing this exposed a harness bug: `run-golden.sh` ran its loop on the
right-hand side of a pipe, so the `status=1` set on a mismatch was lost
in the subshell and the script always exited 0. `make test` would have
passed with every golden file wrong. Fixed in its own commit, and checked
both ways: with the stale `.js` files it exits 1, and after planting a
wrong value in `simple_org3.run` (34 → 35) it prints FAIL and exits 1.
Restoring the file brings the exit status back to 0.

### D-A4. Proof-obligation audit after the dbcert port

0 `Admitted` and 0 `admit` in dbcert's `.v` files, as in D-A0. The
statement guard (`check-statements.py`, base `e26258d` against the port)
compares 2 files and reports 2 STATEMENT differences, neither a lemma:

* `extraction/SQLJSExtraction.v`: extraction directives and comments
  (D25, D26). These are the trusted-base changes.
* `theories/ToEJson.v`: the `query_imp` notation (D25), **pending the
  user's sign-off**.

The one changed proof script (D25) still closes with `Qed`. The trusted
base grows by the four realizers in D26. The axioms are unchanged:
SQLToNRACert's three float axioms, instantiated as `FAAC` (D-A3).

### D29. Review of the open questions (2026-12-14)

The user went through the six open questions one by one:

1. **`query_imp` notation in `ToEJson.v`** (D25): approved as pushed.
2. **The four new extraction realizers** (D26): all four approved, and
   they stay in the trusted base as listed there.
3. **README and opam pins**: pin to the `mandel` forks now, switching back
   to upstream once the ports land there (D31).
4. **`queryExec.js` reading `false`, `0` and `""` as NULL** (D27): fix it
   in a PR of its own off `main`, separate from the port (D32).
5. **The Q*cert source tree at build time**: upstream a JavaScript runtime
   library to Q*cert and link it by name (D30).
6. **PR check-ins**: once a day across all open PRs, instead of every four
   hours.

### D30. Q*cert's JavaScript runtime as a findlib library

Q*cert master already installs its WebAssembly runtime as an OCaml string,
in the findlib library `coq-qcert.runtime.assemblyscript`. mandel/qcert#2
adds the JavaScript runtime the same way, as `coq-qcert.runtime.javascript`
(module `Javascript_runtime`, value `runtime : string`). It is one
`runtimes/javascript/dune` file using v2.1.1's own recipe, and its output is
byte-identical to v2.1.1's `Js_runtime` (checked with `cmp`). `qcert_lib`
does not depend on it, so existing users see no change.

dbcert's `src/Makefile` now links it by name, so a plain `make` works
against an installed Q*cert. `QCERT=<source tree>` is kept as a fallback for
a Q*cert without the library. Both modes produce byte-identical
`dbcert -link` output, and `make test` passes in library mode (85 of 85,
8 of 8). The opam pins of D31 point at `qcert-master-e112de6d`, so #2 has to
be merged there before dbcert can be installed through opam.

### D31. opam metadata for the Rocq 9 chain

Pinning dbcert to the forks only works if the forks themselves can be
installed, and none of the three ports had touched its opam file:

* `coq-qcert.opam` still asked for `coq >= 8.15 & < 8.17` and `coq-jsast`
  (mandel/qcert#3);
* SQLFS's and SQLToNRACert's opam files still asked for `coq = 8.11.2` and
  pinned Q*cert v2.1.1 (new commits on mandel/SQLFormalSemantics#1 and
  mandel/sqltonracert#1).

All four opam files now say `rocq-core` and `rocq-stdlib` `>= 9.0.0`, with
`rocq-core < 9.1` because 9.0.0 is the only version built here. `coq-jsast`
becomes `rocq-jsast`, the name JsAst v4.0.0 is published under; its opam file
says version 3.0.0, so the pins name it `rocq-jsast.3.0.0` at tag `v4.0.0`.
`coq-dbcert.opam` pins all four of Q*cert, JsAst, SQLFS and SQLToNRACert.

One constraint carries over: Q*cert's `wasm 1.0.1` requires OCaml `< 4.13`
in its own opam file. Rocq 9.0 accepts OCaml from 4.09, so an opam switch on
OCaml 4.12 can solve the whole chain, and the README says to use one. This
machine instead uses 4.14.1, with `wasm` built by hand (D19). **None of this
has been exercised with opam**, which is not available here (D1). The
constraints were checked against Rocq 9.0.0's own opam files
(`rocq-runtime`: `ocaml >= 4.09.0`) and JsAst v4.0.0's (`rocq-jsast`).

The README now describes the Rocq 9 toolchain and the forks, names
`74641df` as the last Coq 8.11 version, and explains the `QCERT=` fallback.
Its commented-out instructions for the 8.11 toolchain are removed, since
they were stale.

### D32. The NULL-truthiness bug gets its own PR

As decided in D29, the `queryExec.js` fix from D27 goes in a separate,
small PR off `main`, so the port PR stays about the port.

### D33. dbcert links the SQL front end without Rocq (Phase 2)

D3's plan, carried out. SQLToNRACert's `next` branch (fb6ff71,
`upstream/sqltonracert-frontend-lib.patch`) now also builds its nine
Rocq-free front-end modules (`Basics`, `Utils`, `Sqlcontext`,
`Coq_sql_algebra`, `Sql_ast`, `Sql_parser`, `Sql_lexer`, `ToCoq`,
`Sqlparser`) as the packed module `Sql_frontend`, installed in bytecode
and native code as the findlib package `plugins_datacert.frontend`. Their
dependencies were re-checked with `ocamldep` after the port: the OCaml
standard library only. The plugin still packs the same sources and is
unchanged, and no `.v` file is touched. The user chose this over D3's
fallback, dbcert compiling the files from a SQLToNRACert checkout
(2026-12-16).

dbcert's Makefile links `plugins_datacert.frontend` with
`-open Sql_frontend` instead of the plugin, and with D34 it links no Rocq
library at all, so `-thread` goes too. The native binary is 10 MB (it was
24 MB in Phase 0, with Coq 8.11's libraries linked in). `make test` is unchanged: 85 of 85 unit checks, 8 of 8 golden
cases.

### D34. `Z.frexp` is realized directly; no primitive integer is extracted

D26 realized the primitive integers with `ExtrOCamlInt63` and
`frshiftexp` with the kernel's `Float64`. Both name modules of the Rocq
kernel, which cannot go into a js_of_ocaml build:

* the kernel library needs OCaml threads, which js_of_ocaml 5.6 does not
  provide (`caml_thread_initialize` fails at load time);
* its `Uint63` is chosen when Rocq is built, by the host's word size. The
  63-bit version, built for a 64-bit host, is what is installed, and under
  js_of_ocaml, where OCaml `int` has 32 bits, its constants are truncated:
  js_of_ocaml printed 14 "integer overflow ... the generated code might
  be incorrect" warnings, and none once the kernel was left out.

The only route to those constants is Corelib's `FloatOps.Z.frexp`, which
nothing in the extracted code calls; it is extracted unused. Rocq's
extraction prints primitive-integer literals as `Uint63.of_int (n)`
whatever the directives say, so remapping the `Uint63` operations alone
would still have named the module. Three options went to the user:
dbcert-owned `Uint63`/`Float64` modules for both builds, the same for the
JavaScript build only, or new extraction directives. **The user chose the
directives (2026-12-16).** `SQLJSExtraction.v` now realizes `Z.frexp`
itself, replacing `Require ExtrOCamlInt63` and the `frshiftexp` realizer:

| Constant | Realizer | Why |
|---|---|---|
| `FloatOps.Z.frexp` | `classify_float`: zeros, infinities and NaN give `(f, -2101)`; normal and subnormal floats give OCaml's `frexp f` | Rocq defines it as `(m, to_Z se - shift)` where `(m, se) = frshiftexp f`, `shift = 2101`, and the kernel's `frshiftexp` returns `(f, 0)` on zeros, infinities and NaN and otherwise `frexp` with the exponent shifted by 2101. |

The extracted `sql_query_to_js.ml` now mentions neither `Uint63` nor
`Float64` nor `frshiftexp`, contains no `AXIOM TO BE REALIZED`, and
otherwise differs only by a variable renamed back from `lsr1` to `lsr0`.
This is still a trusted realizer, one constant instead of about thirty,
and it is not on any path the compiler takes. Only an extraction
directive changed: no statement or proof, and still 0 `Admitted`/`admit.`
in dbcert's theories.

### D35. The js_of_ocaml build (Phase 2)

`make -C src js` builds `src/dbcert.js`: the library objects compiled to
bytecode, linked with `extraction/dbcertJS.ml`, then js_of_ocaml.
`dbcertJS.ml` was a stale entry point from the original import, already
listed as dead in ARCHITECTURE.md, and is rewritten. It exports
`compileSQL(sql)`, returning `{ ok }` or `{ error }`, and `runtime`.
`compileSQL` never throws: a non-string argument, an OCaml exception and
`Stack_overflow` each become an `error`.

**Identity with the native build.** `make -C src test-js` compiles
`tests/test_compile_sql.ml` itself with js_of_ocaml and runs it under
Node.js 22: **85 of 85 checks, so every query of the golden corpus gives
byte-identical JavaScript**, and the expected errors are the same.
`tests/test_dbcert_js.js` adds 11 checks of the interface: golden output,
running a compiled query through `queryExec` to the golden result,
non-ASCII literals, and the error cases. js_of_ocaml prints no warning,
and no primitive is missing: `bigstringaf`, which `uri` pulls in, ships
its own JavaScript primitives, passed on the command line.

**Size.** The 80 000 lines of extracted OCaml become:

| js_of_ocaml | Size | gzip -9 |
|---|---|---|
| `--opt 1` | 1 144 809 B | 220 528 B |
| `--opt 2` | 1 144 718 B | 220 484 B |
| `--opt 3` (used) | 1 122 255 B | 213 852 B |

Dead-code elimination is on by default, which is why the bundle is much
smaller than Q*cert's whole library (2.1 MB for `qcert_lib.cma` on its
own). The Q*cert runtime string accounts for 23 KB of it.

**Integers.** OCaml's `int` has 32 bits under js_of_ocaml, against 63
natively, and `nat`/`Z` extract to `int` (D2). So the JavaScript build
refuses integer literals above 2^31−1 = 2 147 483 647, where the native
build accepts up to 2^62−1. This is a refusal, not a wraparound: the
front end's `int_of_string` fails and `compileSQL` returns an error, which
the max_int test pins (D9). The message is currently just
`int_of_string`; naming the construct is Phase 4's job. Separately, the
**native command line** dies with an uncaught `Failure("int_of_string")`
on a literal beyond 2^62−1, although `compile_sql` reports it cleanly:
`compile_all`'s path in `dbcert.ml` lets the exception out. This predates
Phase 2 and is left for Phase 4.

**Stack.** Nested subqueries compile at depth 200 under Node's default
stack (984 KB); at `--stack-size=400` depth 200 overflows, and the
overflow comes back as an `error`, not a crash. Where the limit falls
depends on how warm the JIT is, so it is not a fixed number. Browsers'
stacks are of the same order as Node's.

**wasm_of_ocaml, on paper.** It ships with js_of_ocaml 6.0 and later and
needs OCaml ≥ 4.14 and Binaryen. None is packaged for Ubuntu here and
there is no opam (D1), so it was not built. Its expected trade-off: faster
code, at the price of a larger download (it embeds a WebAssembly copy of
the OCaml runtime, and the output is a `.wasm` plus a JavaScript loader),
WebAssembly GC support in the engine (Node 22, current Chrome and Firefox,
Safari 18.2 and later), and an asynchronous load. It would also give
63-bit native integers, removing the 2^31 limit above. Speed is not
dbcert's bottleneck (see D36), so js_of_ocaml stays the default; this is
worth measuring once opam is available.

### D36. The generated code grows exponentially with expression size

Found while stress-testing the JavaScript build; **it is the compiler's,
not js_of_ocaml's**, and the native build behaves the same. Size of the
JavaScript `dbcert` produces for `SELECT a + a + … + a AS s FROM t` with
n terms:

| n | 2 | 4 | 6 | 8 | 10 | 12 | 14 |
|---|---|---|---|---|---|---|---|
| output | 17 KB | 105 KB | 558 KB | 2.8 MB | 13 MB | 61 MB | none |
| native time | 10 ms | 30 ms | 97 ms | 0.4 s | 2.5 s | 17 s | — |

Each term multiplies the output by about 2.2. Under a 3 GB memory limit,
n = 14 dies with `Stack_overflow`; without one, n = 50 was killed for lack
of memory, in both builds. A `WHERE` with five conditions joined by `AND`
gives 6.5 MB, and ten die with `Stack_overflow` under the same limit.
`-optim` does not help (14.6 MB at n = 10). Nested subqueries and
`UNION`s grow far more slowly: 100 levels or 50 branches give about 5 MB,
and both builds then take about as long (0.7 s for js_of_ocaml, 1.8 s
natively, including writing the files).

This is not a regression of the port, as far as the golden files can
tell: every query in them gives somewhat smaller output on Rocq 9 than it
did on Coq 8.11 (the largest, `nested_queries_nested_6.js`, went from
417 KB to 387 KB). The stress queries themselves were not run on Coq 8.11,
whose build is not in this container. The likely cause is a translation
step that duplicates a sub-expression where it could bind it once (NULL
handling of each operand is the usual suspect); finding it means reading
the verified translation, so it is an open item, not a Phase 2 fix. It
bounds what the library can accept in practice, and DATA-MODEL.md
(Phase 3) should say so.

### D-A5. Proof-obligation audit after Phase 2

0 `Admitted` and 0 `admit.` in dbcert's `.v` files, unchanged. The only
`.v` change is an extraction directive in `SQLJSExtraction.v` (D34); no
statement or proof changed. SQLToNRACert's change (D33) touches no `.v`
file.

### D37. The runtime as an ES module (Phase 3)

`src/runtime/queryExec.js` becomes `src/runtime/queryExec.mjs`, an ES
module exporting `natIn`, `natOut`, `inputTable`, `inputDB`,
`outputTable` and `queryExec`. It had two implicit globals
(`for (column in row)`, `for (tableName in db)`), which wrote `column` and
`tableName` into the global scope on every call; an ES module is strict,
where they would throw, so they are now `const`. It uses no Node.js API.
`tests/test_queryExec.js` checks both: no `require`, `module.exports`,
`process`, `Buffer` or `globalThis` in the source, and no global left
behind after a call.

`src/dbcertRun.js` stays the command line runner, in CommonJS so that the
CommonJS files `dbcert -link` writes keep loading with `require`, and it
reads files, which the module does not. It loads the module with
`import()`, which works from CommonJS on every Node.js version that has
ES modules; `require()` of an ES module would need Node.js 20.19 or 22.12.
Behaviour is unchanged: the golden `.run` files pass as they are.

Q*cert's runtime and the generated code also have to run in strict mode
to be loaded as modules. Checked: all 20 golden queries that have a
database give their golden result when loaded through
`new Function('"use strict"; ' + runtime + query + 'return query;')`.
The runtime is top-level function declarations and three `const`s, with
no Node.js API.

**Known limitation, kept as is.** `outputRow` names each result column by
what follows the last `_` in its key (ARCHITECTURE.md §1(f)). Keys are
`<table alias>_<column>` for a selected column (`_c0_my_col` when the
front end invented the alias) and the bare name for `AS name`, so
`SELECT a AS a_b` comes back as `b`, and a column `my_col` as `col`.
Both the alias and the column may contain `_`, so no rule applied to the
key alone can recover the name. The fix is for the compiler to report
each result column's visible name with the code it generates, which is
Phase 4's API work; this PR is a pure refactor and does not change it.

### D38. Loading compiled queries, and the precompiled mode (Phase 3)

`src/runtime/loader.mjs` turns compiled text into the `query` function
`queryExec` takes. `loadQuery(code, runtime)` evaluates
`"use strict"; runtime; code; return query;` with `new Function`, so the
runtime's functions and `query` stay in a scope of their own: a test
checks that `query`, two runtime functions and the runtime's `DAY`
constant do not reach `globalThis`. Strict mode is safe here (D37).

`new Function` is evaluation at run time, which a Content-Security-Policy
without `'unsafe-eval'` forbids. The precompiled mode avoids it: the
query is written ahead of time as an ES module, the runtime followed by
the query and `export { query };`, and loaded with an ordinary `import`.
Two ways produce the same text, checked byte for byte on `org1`:

* `dbcert -esm` (new option; it implies `-link`) writes `<name>.mjs`.
  `Dbcert_lib.esm_exports` is the final line, beside `module_exports`.
* `moduleSource(code, runtime)` in `loader.mjs`, for build steps written
  in JavaScript around `dbcert.js`.

`dbcertRun.js` runs either kind of file. `tests/run-golden.sh` now also
compiles every case that has a database with `-esm`, runs the modules, and
requires the same results as with `-link`: 20 queries, identical. The
golden files themselves are unchanged.

The loader does not check the code it loads. It runs with the caller's
privileges, so it must come from dbcert, not from a user; the README says
so. The loader validates only that both arguments are strings.

**Checked in a browser.** Chromium (Playwright), with the pages served
under `Content-Security-Policy: script-src 'self'` and again without it:

| Page | With the policy | Without |
|---|---|---|
| precompiled: `import { query } from './queries.mjs'` (from `dbcert -esm`), then `queryExec` | runs, correct result | runs, correct result |
| `dbcert.compileSQL`, then `loadQuery`, then `queryExec` | `compileSQL` works; `loadQuery` throws `EvalError` | runs, correct result |

The harness (a 15-line static server that adds the header, and a
Playwright script) is not in the repository, since Playwright is not a
dependency of dbcert; it belongs with Phase 5's browser tests.

**Globals of `dbcert.js` in a browser.** The same check showed that
`Js.export` (D35) defines `compileSQL` and `runtime` as globals of their
own when there is no CommonJS `module`; D35's comment in `dbcertJS.ml`
named a `jsoo_exports` object that does not exist. `dbcertJS.ml` now keeps
`module.exports` under CommonJS and otherwise defines a single global,
`dbcert`, holding both. Checked in Chromium: `typeof dbcert` is `object`,
`compileSQL` and `runtime` are undefined globally. Node.js tests are
unchanged.

### D39. A NULL result is `null`, whatever its payload (Phase 3)

Found while probing the SQL subset for DATA-MODEL.md: `SELECT NULL AS g`
returned `g: true`, and `SELECT a + NULL` returned `x: 0`.

The verified encoding of values (`value_to_data` in SQLToNRACert's
`jsql/data/TnullTD.v`) represents a value `v` as `{ $left: v }` and a NULL
as `{ $right: d }`, with `d` a default of the column's type: `""` for
text, `0` for integers, `true` for booleans, `0.0` for floats. Compiled
code that produces a NULL produces that encoding. `outputRow` returned
`$right`'s payload, so a NULL computed by the query came out as `""`, `0`
or `true`. It only came out as `null` when the NULL was copied from the
input, where `inputRow` writes `{ $right: null }`.

This is a glue bug: the encoding is the verified one and the decoding was
wrong. `outputRow` now returns `null` for any `$right`. No golden result
changes, since no golden query computes a NULL; new tests pin the cases
above, and fail on the old runtime.

**Not changed: the input side.** `inputRow` writes `{ $right: null }` for a
NULL, which is not the verified encoding, whose payload depends on the
column's type. The runtime does not know the types; the schema does, and
Phase 4's API will have it. For the record, every probe run both ways (set
operations, grouping, `COUNT`) gave the same results with
`{ $right: null }` and with the verified `{ $right: 0n }`, but the
soundness theorem is stated for the verified encoding, so the input side
should be brought in line once the schema is at hand.

### D40. DATA-MODEL.md, and what writing it found (Phase 3)

`DATA-MODEL.md` documents the JSON encoding of databases and results, the
lexical rules, the grammar as `sql_parser.mly` accepts it, the subset that
then compiles ("canonical SQL"), the constructs rejected with their
messages, and the accepted constructs that differ from standard SQL. The
grammar and rejection rules were read from SQLToNRACert's parser and
`toCoq.ml`; the meaning of operators, aggregates and predicates from the
verified translation (`jsql/term/TnullFTN.v`, `TnullATN.v`,
`jsql/formula/TnullFN.v`). Every claim was then checked by running it:
`src/tests/test_data_model.js` holds 52 checks, one per claim, and runs in
`make test-js`, so a change in behaviour fails until the document follows.

Found on the way:

* A NULL computed by a query came back as `true`, `0` or `""`: fixed in
  the runtime (D39).
* **Silent, from missing definitions in the verified translation**:
  `<`, `<=`, `>`, `>=` on strings, `like`, and `=`/`<>` on booleans are
  always UNKNOWN, so they filter out every row; integer plus text is NULL.
  They parse and type-check. Phase 4 is to reject them at compile time.
* **Silent, and what the verified semantics says**: `count(e)` counts
  NULLs; `avg` is integer division by the group's size, NULLs included;
  an aggregate without `group by` over no rows gives no row; `union`
  keeps duplicates; in `intersect` and `except`, a NULL never matches a
  NULL. These are documented semantic differences (Phase 5's rule), not
  glue to patch.
* Every query of that kind was run with input NULLs in both encodings
  (D39), with identical results.
* Not checked anywhere until now: integers must be passed as
  `{ $nat: n }`, and a plain number gives wrong results or a `TypeError`.
  Validation against the schema is Phase 4's.
* `/`, `%`, `^` and `min` are rejected by the typing pass, contrary to
  what reading the verified translation alone suggested (it maps unknown
  symbols to NULL); the typing pass never lets them through.

### D-A6. Proof-obligation audit after Phase 3

Phase 3 touches no `.v` file in any repository. 0 `Admitted` and 0
`admit.` in dbcert, unchanged.

### D41. Rejecting what the verified semantics leaves undefined (Phase 4)

**Problem.** The verified translation gives every SQLCoq query a meaning,
but for some operators on some argument types that meaning is a
placeholder:
- `predicate_to_nraenv_bin` (`jsql/formula/TnullFN.v`) ends with cases
  returning UNKNOWN (`dright dunit`). These cover `<`, `<=`, `>`, `>=` on
  anything but integers; `=` and `<>` on booleans or on two different
  types; and every predicate it does not know, `like` included.
- Integer arithmetic and `sum`/`avg`/`max` (`jsql/term/TnullFTN.v`,
  `TnullATN.v`) return NULL or 0 on other types.

Such a query compiled and ran, and returned no row or NULLs: DATA-MODEL
§4 as of Phase 3. The brief asks for unsupported SQL to fail loudly.

**Decision.** `src/extraction/sql_check.ml` checks the SQLCoq query that
`ToCoq.select` produces, where every column has its type, before the
marshalling. It types each term, with the `null` literal fitting any
type, and rejects with `Dbcert_lib.Unsupported_construct`. The message
names the operator, the types and the fragment of the query:

    Unsupported: < between text and text, in s < 'B'. dbcert orders
    integers only; the verified semantics makes this comparison UNKNOWN,
    so no row would pass.

What it accepts is exactly what the verified definitions give a meaning
to, plus comparisons with the `null` literal, which are UNKNOWN in SQL as
well. `IN` on booleans is accepted, because it compares values directly
rather than through `=`, and it gives SQL's answer.

**Why in dbcert, not in the front end.** The check is about what *this*
verified translation defines, so it belongs next to the call to it. It
can only reject, never rewrite. Every query dbcert compiles still reaches
`sql_query_to_js` exactly as `ToCoq` produced it, so the check adds
nothing to the trusted base for the results of the queries that run.
What it adds to the trust is only that it is not too lax.
(Since then it also rejects a column name used with two types in one
record: the extracted code, unlike the proved one, names fields without
their types, so there the results do depend on the check.)

**Found on the way, and rejected too.** Two shapes returned no row
whatever the data, checked on `next` before this change:
- `(select * from table1) union (table table0)` with rows in both;
- `(a, b, c) in (table table0)`.

`ToCoq` renames the right-hand side of a set operation, and the values
on the left of `in`, with `ToCoq.string_of_attribute_name`, which joins a
table and a column with `_`. The marshalling
(`typed_attribute_name_to_extracted`) joins the other side's qualified
columns with `.`. So the two sides have different attributes (`t.a`
against `t_a`) and no tuple ever matches. Listed columns (`select a, b
from t`) are unqualified and unaffected.

Queries 44 to 47 of `tests/unit.sql` have these shapes. They had golden
JavaScript but no database, so nothing ever ran them. They are now
expected rejections, and their golden files are removed. Fixing `ToCoq`
in SQLToNRACert would make them work; that is an upstream candidate
(PROGRESS).

**Also documented.** `sum` over a group where every value is NULL gives
0, not NULL (`TnullATN.v` drops the NULLs and adds what is left): a new
row in DATA-MODEL §4.

**Follow-up, decided with the user: move the check into Rocq later.**
Since the check only rejects, it cannot make a compiled query compute
something other than the proved semantics. But the guarantee one wants
(it rejects exactly the queries whose meaning is a placeholder) is only
tested here, not proved. A Rocq `check` in dbcert's theories, with
soundness and completeness theorems against the fallback branches of the
Tnull translations, is to replace the type part of `sql_check.ml`. The
naming part is to be replaced by a fix to the front end. PROGRESS, open
items, has the plan.

### D42. The compiler reports the result's columns and the schema (Phase 4)

**Problem.** The rows a compiled query returns hold each column under a
name the typing pass makes up:
- `_c0_a` for `select a`;
- `_c1` for `select a + b`;
- `_c0.a` for `select *`.

The runtime guessed the user's names by keeping what follows the last
`_`, which cut names that contain `_` (`my_name` came back as `name`) and
gave `c0.a` for `select *` (D37). A library must return the names the
query gives. To check its input, it also needs the schema.

**Decision.** `Dbcert_lib.compile` returns the code with:
- the result's columns, from `ToCoq.sql_sort` of the typed query;
- the tables of the CREATE TABLE statements, in declaration order.

Each column carries:
- `key`: the attribute name the verified compiler is given, which the
  generated code uses unchanged as the property name. This is built as in
  `Sql_compiler.typed_attribute_name_to_extracted`.
- `type`: from the sort.
- `name`: from the query as written (`written_names`). That is the `AS`
  name; else the column's own name (`a` for `x.a`); else the expression's
  SQL text (`a + b`, `count(*)`, as alasql does). For `select *` and
  `table t`, it is the sort's own column name.

`dbcert.js` exports this as `compile(sql)`, which returns
`{ ok: { code, columns, tables } }`. `compileSQL` is unchanged.
`queryExec(query, db, columns)` reads each column from its key and names
it. Without `columns` it guesses as before, so `dbcertRun.js`, the CLI
and the golden files are unchanged.

**Checked.** `tests/test_dbcert_js.js` runs 15 queries covering:
- aliases, names containing `_`, expressions, aggregates;
- `select *` over one table and over a join, and `table t`;
- a renamed subquery, `union` and `except`.

For each, the keys are exactly the properties of every row the code
returns, and the names and types are the expected ones.

**Not handled here.** Two result columns may have the same name
(`select x.a, y.a from t x, t y`); `queryExec` keeps the last. The
library is to refuse such queries.

### D43. The `DBCert` library (Phase 4)

`src/lib/index.mts`: the alasql-like API the brief asks for, `new
DBCert()`, `db.tables.x = [...]`, `db.exec(sql, params)`,
`db.compile(sql)`, synchronous and with no I/O. It is TypeScript, built
by `tsc -p src/lib` (`make -C src lib`) into `index.mjs` and
`index.d.mts`, with `lib: es2022` only, so it needs neither the DOM's nor
Node.js's types. Choices:

* **Schema.** The instance keeps the tables `create table` declared, and
  puts them, as SQL text, in front of every query it compiles. `exec`
  takes any number of `create table`s and at most one query. To tell
  which, it calls a new `declare(sql)` in `dbcert.js`
  (`Dbcert_lib.declarations`), which parses without compiling. Declaring
  a table twice is an error, in one text or across calls. There is no
  `drop` or `alter`: the parser has neither.
* **Input.**
  - Rows are plain objects: `int` takes a safe-integer number or a
    bigint, `text` a string, `bool` a boolean; `null` or a missing
    property is NULL.
  - A wrong type, an undeclared property, or a table that is not an array
    is a `TypeError` naming the table, row and column.
  - NULLs are passed in the verified encoding, `{ $right: d }` with the
    type's default (0n, "", true), which closes D39's gap between the
    runtime's `{ $right: null }` and what the soundness theorem
    assumes. Tests check that `a = 0` and `s = ''` do not match NULLs.
* **Only the tables a query reads are checked.** The database passed to
  the compiled code is a `Proxy`: the code reads table `t` as
  `recDot(constants0, "t")`, an own-property lookup, and the proxy
  checks and encodes `t` then, once per run. Rows are read when the query
  runs, so a statement sees later changes to `db.tables`.
* **Output.**
  - Columns are named and typed as `compile` reports them (D42).
  - Integers are numbers, and a `RangeError` beyond ±(2^53 − 1), or
    bigints with `{ integers: 'bigint' }`.
  - Two result columns with the same name are an `SQLError` at compile
    time, since one would overwrite the other.
* **Errors.** SQL that dbcert does not accept throws an `SQLError`
  carrying the compiler's message, which names the construct (D41) or
  gives the syntax error's offset.
* **Parameters** (`?`). The compiler has no parameters, so each becomes a
  literal before compiling.
  - Placeholders are found outside string literals and `--` comments.
  - Strings are written with the lexer's escapes (`\'`, `\\`, `\n`,
    `\t`), so any string can be passed. DATA-MODEL §1 says only that
    `''` is not an escape.
  - A parameter's type is checked as a literal's would be (`a = ?` with
    `'7'` is the D41 error).
  - Integer parameters must be within ±2147483647. Integer literals are
    read into a 32-bit OCaml int in `dbcert.js` (D35), and larger ones
    used to fail with `int_of_string`.
  - A query is compiled once per distinct text; an instance caches its
    last 256 compiled queries.
  - `compile(sql)` with parameters compiles the query once with NULLs in
    their place, so that every error not caused by a value is reported
    when `compile` is called.
* **Precompiled mode.** `precompile(sql)` returns an ES module: the
  `moduleSource` of D38 plus `columns` and `tables`. `load(module)` runs
  it without compiling, after checking that this instance declares the
  same tables. That is what a page with a CSP needs. Such a query takes
  no parameters.
* **Finding the compiler.** `options.compiler`; else the global `dbcert`
  (a browser that loaded `dbcert.js`); else, under Node.js,
  `../dbcert.js` through `process.getBuiltinModule('node:module')`. This
  keeps a static import of a Node.js module out of the browser.

**Correction to D38: the globals of `dbcert.js`.** Loading `dbcert.js`
also defined `jsoo_create_file` and `caml_fs_tmp`, in Chromium and under
Node.js. D38's check had looked only for `compileSQL` and `runtime`.
js_of_ocaml's file-system initialisation sets both at start-up and is
the only code that reads them. `dbcertJS.ml` now deletes them once it has
loaded. Checked: in Chromium only `dbcert` remains, and under Node.js
`test_lib.mjs` finds no new global after loading the compiler and the
library.

**Checked.** `src/tests/test_lib.mjs`, 31 checks, in `make test-js`.
They cover:
- declaring tables;
- names and NULLs both ways;
- the §4 differences through the library;
- `SQLError` messages;
- integers and bigints, and row checking;
- the lazy proxy, and statements seeing later changes;
- parameters, including every special character in strings;
- `compile`, and precompile/load through a real `import` of the written
  module, with a stand-in compiler that cannot compile.

The library also agrees with every golden `.run` file (7 cases, 20
queries), from its own encoding of the same databases. Rows are compared
by their values, since the golden names are the old guessed ones. Run ad
hoc in Chromium: the library, loaded as a module with `dbcert.js` from a
script tag, runs a query with a parameter and throws the `SQLError` for
`like`. That browser check is not in the repository: Playwright is not a
dependency, and the browser tests are Phase 5's.

### D44. Error messages that name the construct (Phase 4)

**Problem.** Phase 4 asks that unsupported SQL fail loudly, naming the
construct. D41 did that for what the verified semantics leaves
undefined. The other refusals still spoke in the compiler's terms:

- the parser gave a byte offset (`At offset 54: syntax error.`), and the
  library's offsets counted the schema it puts in front of the query;
- a text whose last statement had no `;` compiled nothing and said
  nothing: the lexer's end of file ended the statement loop. `exec`
  returned 0 for `select a from t`, and `create table t (a int)` declared
  no table;
- the typing pass raised `Not_found` for an unknown table or alias, and
  `Invalid_argument("List.map2")` for a `union` of queries with different
  numbers of columns, which the native command line printed as an
  uncaught exception and `dbcert.js` as `compile: Not_found`;
- the verified compiler's four checks return only the refused query,
  which dbcert printed in SQL algebra (`SQLAlg query is ill formed (case
  1)` and four lines of `Q_Pi (_Select_List ...`): this is how a column
  neither grouped nor aggregated, an alias reused by a subquery, `group
  by a + b`, or `t.a` for a table named `s` came out;
- the lexer failed with ocamllex's own `lexing: empty token` on a
  character it does not know, on a string still open at the end of the
  text, and on a `--` comment on the last line.

**Decision.** A new module, `src/extraction/sql_explain.ml`, writes the
messages, and runs only once the SQL has been refused.

* **Positions.** `Dbcert_lib.statements` now runs the statement loop for
  `compile_all` and `declarations`. It wraps the lexer to record where
  each token starts, so a syntax error gives the line, the column (in
  characters) and the token, and a lexing error the position of the
  character or of the string at fault. The library parses the caller's
  text as given, with each `?` replaced by `0`, a literal of the same
  length, so positions are in that text.
* **Hints**, for syntax errors whose cause is known from the token or the
  one before it: keywords in upper case (the lexer knows them only in
  lower case), `group  by` with two spaces, `''` inside a string, a
  decimal number, `a-1` read as `a` `-1`, a `select` without `from`, and
  words dbcert's grammar lacks (`limit`, `join`, `is`, `between`, ...).
* **A missing `;`** is an error naming the statement's position.
* **The lexer** is given the text with a newline after it, which closes
  a final `--` comment and turns a string left open at the end into the
  lexer's own "not terminated" error.
* **The typing pass's** `Failure` messages are reworded; its `Not_found`
  and `Invalid_argument` are caught in `compile_query` and explained.
* **The verified compiler's refusals.** The error constructors keep the
  algebra (`{ explanation; sqlalg }`), so the message no longer prints
  it, and `dbcert -verbose` still does. The explanation comes from a
  walk of the query as written, with the items of each `from` in scope;
  the first cause found is reported (ARCHITECTURE §1 lists them). Where
  there is a way to write the query that compiles, the message gives it:
  `a as a` in the subquery, or naming its columns, for a subquery's
  column without `as`; a subquery for `group by` on an expression.
* **When the walk finds no cause**, the message says so, names the check
  that refused the query, and prints the query as the front end typed it
  (SQLCoq, which reads like SQL), not the algebra.
* **The command line** prints a whole-file error as `file.sql: message` on
  stderr, and exits with 2, as the uncaught exception did.
* **Wording.** SQL constructs named in prose are in upper case, as in
  D41's messages (`GROUP BY`, `CREATE TABLE`); what to write is in lower
  case, as the lexer requires (`write select`, `group by a`).

**Why after the refusal, and in OCaml.** The explanation decides
nothing: a query that the checks accept compiles whatever this module
would say about it, so it adds nothing to the trusted base, like D41's
check, and less. It is also best effort. The walk models the front end's
name resolution only as far as the messages need, so, should it be
wrong, the cost is a less helpful message, never a wrong result. Two
guards keep it honest. `tests/test_compile_sql.ml` runs the walk, at
every stage, on every query of the test corpus that compiles (70) and on
17 more shaped like the ones it explains, and checks that it finds
nothing to blame. A cause it reports must be really there: each one is
an error in SQL too, except the alias reused by a subquery, which is
reported only when the two items share a column name, which is when
`well_formed_q`'s freshness condition (`fresh_att_in_env`) fails.

**Two front-end limitations it explains rather than fixes:**
- a subquery's column without `as` gets a name of the typing pass's
  making (`_c0.a`), so `select a from (select a from t) q` fails. This is
  the naming bug of D41 again, in `toCoq.ml`, an upstream candidate;
- an alias reused by a subquery is legal SQL that the verified
  compiler's freshness condition refuses.

**Correction to D7.** D7 says the outer result of `compile_all` fails
only on lexing and syntax errors. Since Phase 1 it also failed when the
typing pass raised `Failure` (an unknown column, `distinct`), and the
typing pass's other exceptions escaped it. Now: the outer result fails on
lexing and syntax errors, on text that ends inside a statement, on
`insert`, and when the typing pass refuses a query, always with an
explanation. A query the verified compiler refuses still has its own
error in the list.

**Also resolved.** D35's open item: an integer literal beyond the host's
`int` (2^62−1 native, 2^31−1 in `dbcert.js`) is now `Lexing error at
line l, column c: the integer ... is too large.` in both builds, rather
than an uncaught exception (native) or `int_of_string` (JavaScript).

**Checked.**
- `tests/golden/unit.out` changes for the four queries of
  `tests/unit.sql` the verified compiler refuses, and nowhere else: three
  `GROUP BY` on an expression, and the alias reused by a subquery.
- `test_compile_sql` has 172 checks (85 before), native and under
  js_of_ocaml.
- `test_dbcert_js.js` checks the exact message for a missing `;`, an
  unterminated string, an unexpected character, an unknown table and a
  syntax error.
- `test_data_model.js` checks the §3 messages.
- `test_lib.mjs` checks that positions are in the caller's text, with
  parameters and non-ASCII characters, that a missing `;` is refused, and
  the explanations through `SQLError`.

### D45. Tables as parameters (Phase 4, follow-up)

**Problem.** The brief's example is `db.exec('SELECT * FROM ? WHERE
salary > ?', [rows, 50])`: a `?` can stand for a table as well as a
value. D43 did values only. A `?` after `from` became a literal, and the
query a syntax error. Phase 4 was reported done without it; this
corrects that.

**Decision.**

* **Which `?` is a table** is decided by the grammar, by where it is,
  not by the value passed: a `?` where a table may be (`from ?`, `from
  t, ?`, `table ?`) is a table, any other a value (D47). The value must
  then be an array of rows, and an array anywhere else is a `TypeError`
  that says so. Deciding by position keeps a mistake (an array for a
  value, a number for a table) a clear error rather than a query the
  compiler then refuses in its own words.
* **The table's columns** are every property some row has, in order of
  first appearance, each typed by its non-null values: integers (numbers
  or bigints) `int`, strings `text`, booleans `bool`. A missing property
  is NULL. Refused:
  - as a `TypeError`, an empty array, or a column NULL in every row,
    since there is no type to tell (the error says to declare the table
    instead), a column with values of two types, or a value of no SQL
    type;
  - as an `SQLError`, a column SQL cannot name (not an identifier, or a
    keyword), which `dbcert.js` checks with the lexer:
    `Parameter 1 has a column "my col", which SQL cannot name.`
* **How it is run.** dbcert declares the table for the statement under a
  name, `dbcert_param_<n>`, with `_` added while it clashes with a
  declared table, and puts that name in the place of the `?` in the
  parsed query. Its rows go to the compiled code through the same
  encoding and checks as `db.tables`. It is not declared in the schema
  and does not go in `db.tables`: it lives for one run.
* **`compile`** with a table parameter only parses the query when it is
  called, and compiles it at each run. The columns are known only then,
  so the compiled form is cached per set of columns and values, like a
  query with values.
* **Positions.** The `?` is a token of the grammar, so a syntax error at
  one names it (`at "?"`), at its line and column in the caller's text.

**What it does not change.** The query is compiled by the verified
compiler like any other: a table parameter is, to it, a declared table.
The inference is glue, outside the trusted base, like the rest of
`index.mts`: it can make a query fail to compile, not change what it
computes. The rows are checked against the inferred columns as
`db.tables` are against declared ones.

**Checked.** `test_lib.mjs`, 3 new checks (37). They cover a table
parameter with a value parameter, `group by`, `table ?`, `in (select
... from ?)`, two table parameters joined, one next to a declared table,
a missing property, the schema and `db.tables` left alone, statements
across sets of columns, and each error.

**First version, replaced.** The first version of this change found the
`?` with a tokenizer of the library's own, `src/lib/sql.mts`, which
mirrored the lexer's tokens, and substituted names and literals in the
text. D47 replaced it.

### D46. INSERT, UPDATE and DELETE, unverified (Phase 4, follow-up)

**Problem.** The brief asks for "CREATE TABLE / INSERT / UPDATE / DELETE
in plain JS with a tiny parser, clearly marked unverified. SELECT always
goes through the verified path." D43 did CREATE TABLE only: `insert` got
`Unsupported: INSERT`, and `update` and `delete` a syntax error.

**Decision.**

* **The grammar reads them**, not a parser of the library's own (D47):
  SQLToNRACert's parser now has `insert ... values`, `insert ...
  select`, `update ... set ... [where]` and `delete from ... [where]`.
  This departs from the brief's "tiny parser" in JavaScript, for one
  grammar of SQL rather than two; the part the brief wants unverified
  still is.
* **dbcert plans them**, in OCaml (`src/extraction/sql_prepare.ml`,
  `plan`), and `dbcert.js` returns the plan to the library (`prepare`):
  - `insert ... values`: whole rows, in the order of the table's
    columns, NULL in those the statement does not name, each literal and
    parameter checked against its column's type;
  - `insert ... select`: the query, compiled, and the columns its result
    columns go to, checked to match in number and type;
  - `update` and `delete`: a query, compiled, that picks the rows to
    change and computes their new values, and the values to store that
    are literals or parameters.
* **Conditions and expressions go through the verified compiler.** For
  `update t set a = e where c`, the plan's query is `select dbcert_row,
  e as dbcert_set_1 from t where c;`, over `t` with one more `int`
  column, `dbcert_row`, holding each row's place (with `_` added while
  `t` has such a column). dbcert builds it as an AST from the parsed
  statement, so no SQL text is generated. The rows the query returns
  are the rows to change, and its columns their new values. `delete` is
  the same without the values; with no `where` and nothing computed
  there is no query, and every row changes. So which rows a condition
  selects, and with what three-valued logic, is the verified
  semantics', and `where`, `set` and the query accept what a query
  accepts there. Evaluating them in JavaScript would have been a second,
  unverified semantics of the same expressions.
  - Rejected: giving the numbered copy a fresh name and the alias `t`
    (`from dbcert_target t`). The front end then types a subquery's
    `from t` with the alias's columns, and the verified compiler refuses
    `delete from t where a in (select a from t ...)`. With the numbered
    table under its own name, such a subquery sees the extra column too,
    which only `select *` there can notice; DATA-MODEL §3 says so.
* **What is unverified, and trusted.** The plan (`sql_prepare.ml`), and,
  in the library, picking the rows by `dbcert_row` and storing the
  values. A type mismatch is an `SQLError` naming the statement and
  column, as the compiler's type errors are (`INSERT INTO t: column a is
  int, not '1'.`); a value that is no SQL value at all is a `TypeError`,
  as for queries. Integers written follow the `integers` option: numbers
  by default, bigints under `integers: 'bigint'`.
* **New arrays, not mutation.** A statement puts a new array in
  `tables.t`, with new objects for the rows it changes. The caller's
  arrays and rows are never written to. This also makes `exec` all or
  nothing at little cost: it remembers the arrays it replaced, and the
  schema, and puts them back if a statement fails.
* **Statements run in order.** `exec` used to declare every table of the
  text, then compile its query against all of them. It now runs the
  statements one after the other, so that `create table u ...; insert
  into u ...; select ... from u;` works; a query sees the tables
  declared before it. `dbcert.js` parses the whole text first, so that
  a syntax error anywhere stops it before anything runs.
* **What `exec` returns.** The query's rows if it runs one; else the
  number of rows inserted, updated and deleted, summed; else the number
  of tables declared, as before. `compile` and `precompile` take
  queries only, and say to use `exec`. The compiler and the command line
  refuse DML: `Unsupported: UPDATE. dbcert compiles CREATE TABLE
  statements and queries only.`
* **Hints.** Two syntax errors get a hint of their own in
  `sql_explain.ml`: an expression in `values` (use `insert ... select`)
  and `delete t` (`delete from t`). `UPDATE` and `DELETE` in upper case
  get the hint every keyword gets: keywords are lower case.

**What it does not change.** No `.v` file. The verified compiler
compiles every query the library runs, those planned for DML included;
the plan and its application are in the trusted base, and the README
lists them there.

**Limits.** `set f = a > 1` cannot be written: the grammar has no
boolean-valued terms, only conditions. No constraints are enforced (the
`primary key`, `references` and `not null` that `create table` parses
included), no `returning`, no aliases on the table. Integer literals in
`values`, and integer parameters, are held to ±2147483647, since
`dbcert.js` reads them into 32-bit OCaml integers (D35); larger integers
can only come in through `db.tables`. The first version of this change,
which read `values` in JavaScript, did not have that limit; fixing D35
removes it.

**Checked.** `test_lib.mjs`, 8 new checks (45). They cover literals of
each type, negative integers, string escapes, a column list with the
rest NULL, parameters across statements, `insert ... select`, `update`
with three-valued logic and several `set`s, new arrays and untouched
rows, `delete` with a subquery on the same table and with a table
parameter, the order of statements, rollback of a `create table`, an
`insert` and an `update` when a later query fails, a table with its own
`dbcert_row` column, bigints, and each error with its message and
position. `test_compile_sql.ml` checks the plans themselves (D47). The
README example runs as written.

**First version, replaced.** The first version of this change parsed
DML in the library (`src/lib/dml.mts`) and built the queries as SQL
text from slices of the caller's, mapping error positions back. D47
replaced it.

### D47. One grammar: parameters and DML in the parser, binding on the AST (Phase 4, follow-up)

**Problem.** D45 and D46, as first written, gave the library a tokenizer
(`src/lib/sql.mts`, 225 lines) and a DML parser (`src/lib/dml.mts`, 182
lines) of its own, beside SQLToNRACert's lexer and parser. Parameters
were found in the text and substituted as text; DML queries were built
as text from slices of the caller's, with a map to put error positions
back. That is a second grammar of SQL to keep in step with the first,
by hand: a change to the lexer (a new keyword, an escape) would have
made the two disagree on what a statement is, silently. dbcert's
maintainers also maintain SQLToNRACert, so the grammar can simply say
what the library needs.

**Decision.**

* **SQLToNRACert's grammar owns the syntax**
  ([mandel/sqltonracert#2](https://github.com/mandel/sqltonracert/pull/2),
  `upstream/sqltonracert-parameters-dml.patch`): `?` is a token, a value
  (`VParam`), a table in FROM (`Basic_param`) or `table ?`
  (`Sql_table_param`); `update`, `set` and `delete` are keywords; INSERT
  takes `values` or a query; UPDATE and DELETE are statements. Each `?`
  carries its byte offset, so parameters are numbered in text order
  whatever order the parser reduces them in. Its translation to Coq
  refuses all of these by name; no `.v` file changes.
* **dbcert binds and plans on the AST** (`src/extraction/sql_prepare.ml`):
  `bind` replaces each `VParam` by a value and each table `?` by the
  name it is declared under, and `plan` turns DML into rows or a query
  (D46). `dbcert_lib.ml` adds `parse` (the statements of a text and its
  placeholders, with their lines and columns) and `prepare` (one
  statement, against a schema, with its parameters: a compiled query,
  or a DML plan), and `dbcertJS.ml` exports both.
* **The library never reads SQL text.** It calls `parse` and `prepare`,
  tags each value parameter with its type for OCaml (`{ int: "42" }`,
  `{ text }`, `{ bool }`, `null`), gives each table parameter as its
  inferred columns, and applies what comes back. It caches parses by
  text, and prepared statements by text, statement, schema and
  parameters. `sql.mts`, `dml.mts`, the text substitution, the blanking
  of DML before the compiler's check and the mapping of error positions
  are gone; positions are the parser's, in the caller's text.
* **The command line and `compileSQL`** see the new syntax and refuse
  it, naming it: `Unsupported: the parameter ? at line 2, column 27.
  dbcert compiles queries without parameters; the JavaScript library
  binds them.`, and `Unsupported: UPDATE. ...`.

**Trust.** `bind` and `plan` sit between the parser and the typing
pass, as unverified as either: a mistake in `bind` could put a wrong
value in a query. They are small, structural maps over the AST, and the
README lists them in the trusted base. They replace text substitution,
which was in the trusted base too, and had to get string escapes and
negative numbers right.

**Changes a user can see.**
* Value parameters that do not fit their column are reported with the
  value as SQL writes it: `UPDATE t: column a is int, not 'two'
  (parameter 3).` (was `"two"`).
* A table-parameter column SQL cannot name is an `SQLError` (was a
  `TypeError`), since only the lexer can tell.
* Integers stored by `insert` and `update` are held to ±2147483647, and
  follow the `integers` option (D46).

**Checked.** `make test`: native 185 of 185, 13 of them new, on
`parse` (statements, placeholder positions), `prepare` (a query with
values, a table parameter, a column SQL cannot name, `insert` rows with
NULLs for unnamed columns, an `update` plan with fixed and computed
columns and a table parameter, a `delete` with no query) and its
errors, and the command line's refusals; golden 8 of 8, unchanged.
`make test-js`: 185, 39, 68 and `test_lib.mjs` 45 of 45.
`.v` files touched: 0. `Admitted` / `admit.`: 0 / 0.

### D48. The corpus through the library (Phase 5)

**Problem.** The brief asks for the `src/tests` corpus to be run through
the library. The library's checks (D43) compared its rows with the 7
golden `.run` files, but nothing held what it compiles to the command
line's: a query could compile differently through `parse` and `prepare`
(D47), or be refused with a different message, and only change results
on data the corpus does not have. `unit.sql`, 58 queries with no
database, was not run through the library at all.

**Decision.** `src/tests/test_corpus.mjs`, run by `make test-js`,
takes the 8 cases of `tests/run-golden.sh` and, for every query:

* runs `parse` on the whole file and `prepare` on the query, against the
  tables declared before it, as `DBCert.exec` does, and requires the
  golden code (`golden/<case>[_<i>].js`) byte for byte, or, for a query
  the command line refused, the same message as in `golden/<case>.out`;
* for the 7 cases with a database, runs the query with `DBCert.exec` on
  the database, given to the library as plain rows, and requires the
  golden rows, compared as multisets of values (column names differ
  where the old runtime guessed them, D37).

The golden-rows check moves there from `test_lib.mjs`, which keeps to the
library's behaviour.

**What it shows.** The library, under js_of_ocaml, compiles every
corpus query exactly as the native command line does; the binding of
D47 changes nothing for a query without parameters; and the library's
encoding of the input (typed NULLs, plain numbers) gives the rows the
golden runs gave.

**Checked.** 78 queries: 70 compile to the golden code, 8 are refused
with the golden message; 20 run on a database with the golden rows.
`test_lib.mjs` 38 of 38 (7 golden-rows checks moved out), the other
suites unchanged.

### D49. Property tests of the marshalling, and a js_of_ocaml string bug (Phase 5)

**Problem.** The brief asks for property tests of the marshalling
round-trips. Values cross two borders: rows go from JavaScript into the
compiled code and back through the library's encoding (typed NULLs,
BigInts, D43); parameters and SQL text go into `dbcert.js`, through
js_of_ocaml's conversion to OCaml strings, and come back inside the
generated code.

**Decision.** `src/tests/test_properties.mjs`, with fast-check (a
development dependency in `src/tests/package.json`, outside the dbcert
package), and `make -C src test-properties` (`RUNS=` cases per property,
100 by default). Eleven properties:

* rows put in `db.tables` come back from `select *`, NULL given as `null`
  or as a missing property, column names and types random;
* integers beyond 2^53 come back as bigints under `integers: 'bigint'`,
  and are a `RangeError`, never rounded, as numbers;
* a table parameter comes back from `select * from ?`;
* a value parameter (integer, text, boolean, NULL) comes back from
  `select ? as x`, text with quotes, backslashes, line ends and `--`
  included;
* `where s = ?` and `where a < ?` keep exactly the rows a JavaScript
  filter keeps, no NULL;
* rows inserted with parameters come back from `select *`, and `update
  ... set s = ? where a > ?` changes exactly the rows it should;
* text at the edges of the surrogates comes back unchanged, as a
  parameter and as a literal; text with a lone surrogate is refused.

**What they found.** js_of_ocaml 5.6's own conversions between
JavaScript strings and OCaml's UTF-8 (`caml_utf8_of_utf16` and
`caml_utf16_of_utf8` in its runtime's `mlBytes.js`) are off by one at
the surrogates. Going in, the high surrogate `0xDBFF` counts as
unmatched, so the 1024 code points U+10FC00 to U+10FFFF each became two
U+FFFD; coming out, U+D7FF became U+FFFD. Both hit the SQL text, its
literals and text parameters. A lone surrogate, which is not Unicode
text, was also turned into U+FFFD silently.

* `dbcertJS.ml` converts strings with the JavaScript engine's UTF-8
  codec (`encodeURIComponent`, `decodeURIComponent`) instead, in both
  directions, for everything it takes and returns.
* A string with a lone surrogate has no UTF-8 form: `dbcert.js` returns
  an error for it, and the library throws a `TypeError` before calling
  it, for the SQL and for text parameters. Rows in `db.tables` never
  reach OCaml and are not affected.
* `upstream/js_of_ocaml-utf8-surrogates.patch` fixes the three bounds in
  js_of_ocaml; with it, both functions agree with the engine on all
  1 112 064 scalar values. It is recorded, not proposed; dbcert does not
  depend on it.

The other ten properties found nothing at 1000 cases each.

**Checked.** `test_properties.mjs` 11 of 11, at 100 and at 1000 cases
per property (about 25 s). `test_dbcert_js.js` 41 of 41 (2 new: the
edge code points through `compile` and `compileSQL`, and lone
surrogates refused by each entry point). The other suites unchanged.

### D50. Three bugs in Q*cert's JavaScript runtime (Phase 5)

**Problem.** The differential tests (D52) compare dbcert's results with
SQLite's. Their first runs found results that depended on the order of
the input rows: `select a, b from t intersect select c, d from u` kept
or dropped a row depending on where a row of NULLs sat in `u`. Those
results did not come from the verified compiler: the generated code
calls Q*cert's JavaScript runtime, which is trusted, and the operators
SQL compiles to are defined in Coq (Q*cert's `Utils/Bag.v`), so the
runtime has to compute the same. Three of its functions did not.

* `compare` is not a total order. On two objects whose field sets
  differ, it returned -1 whichever came first: `{$left: x}` against
  `{$right: y}`, which is a value against a NULL, was -1 both ways.
  `minus` and `min`, what `except` and `intersect` compile to
  (`OpBagDiff`, `OpBagMin`), sort both bags with it and merge them, so
  their results depended on the input order. DATA-MODEL §4 recorded one
  such result as the semantics ("a NULL never matches a NULL").
* `min` keeps the right-hand element after a match, so every copy on the
  left matched the same copy on the right: `min([x, x], [x])` was
  `[x, x]`, where `bmin` gives the minimum of the multiplicities, `[x]`.
* `natMax` and `natMin` start from `content[0] || 0`, the number 0, not
  the BigInt `0n`, when the bag is empty or its first element is `0n`.
  `equal(0, 0n)` is false, so `having max(b) = 0` dropped the group
  whose maximum was 0, or whose `b` was NULL in every row.

**Decision.** Fix the runtime where it lives, in Q*cert, rather than
patch it in dbcert: `upstream/qcert-js-bag-operations.patch`, against
the `next` branch of the `mandel/qcert` fork. `compare` orders two
objects lexicographically on their sorted (field, value) pairs, then on
their number of fields; it still returns 0 exactly when the fields and
the values agree, so `equal`, and what is built on it (`distinct`,
grouping, `contains`), is unchanged. `min` advances past the element it
matched, as `minus` and `max` do. `natMin` and `natMax` start from `0n`
on the empty bag, as Coq's `bnummin` and `bnummax` do, and from the
first element otherwise. dbcert links the runtime from the findlib
package `coq-qcert.runtime.javascript` (D30), so it picks the fix up
once Q*cert's `next` has it; nothing in dbcert's sources changes.

`src/tests/test_runtime.mjs`, run by `make -C src test-properties`,
checks the runtime that `dbcert.js` links against the Coq definitions,
with fast-check: `compare` is antisymmetric and transitive, and 0
exactly on equal values; `union`, `minus`, `min` and `max` give each
value m + n, max(0, m − n), min(m, n) and max(m, n) times; `natMax`,
`natMin` and `natSum` agree with `bnummax`, `bnummin` and the sum. On
the runtime before the fix, 7 of its 10 properties fail; after it, none.

DATA-MODEL §4 now says what the semantics says: `intersect` and
`except` keep duplicates, like `intersect all` and `except all`, and
match NULLs with NULLs, as SQL's set operations do; and `max` of a
group that is NULL in every row is 0, a row that was missing.

**Checked.** With the patched runtime installed: `test_runtime.mjs` 10
of 10 at 1000 cases per property; `test_data_model.js` 71 of 71 (the
two `intersect`/`except` rows corrected, three new: duplicates kept by
`intersect`, `max` of NULLs, `having max(b) = 0`). The other suites
unchanged. `.v` files touched: 0. `Admitted` / `admit.`: 0 / 0.

### D51. The precedence of union, intersect and except (Phase 5)

**Problem.** The differential tests (D52), once they chained set
operations, found that SQLToNRACert's parser grouped them to the right:
`q1 union q2 except q3` was `q1 union (q2 except q3)`, and `q1
intersect q2 union q3` was `q1 intersect (q2 union q3)`. SQL makes
`union` and `except` left-associative, and `intersect` bind more
tightly, so both queries mean something else there, and the results
differed silently. The cause is in `sql_parser.mly`: the rule `expr:
expr setop expr` reaches the operator through the nonterminal `setop`,
so no precedence can apply to it; menhir reports a shift/reduce
conflict and resolves it by shifting.

**Decision.** Fix the grammar, in SQLToNRACert:
`upstream/sqltonracert-setop-precedence.patch`, against the `next`
branch of the `mandel/sqltonracert` mirror. `setop` becomes `%inline`,
so that the rule carries the operator's token, and `%left UNION EXCEPT`
and `%left INTERSECT` give the three SQL's precedence. The conflict
goes. The four that remain predate it, all at a `)`, between a
parenthesised condition and a parenthesised term or `not`; one of them
is why `true` cannot come right before a `)` (D52). A query with one set operation, or with parentheses, parses as
before, and that is every query in SQLToNRACert's `Test.v` and in
dbcert's corpus. dbcert links the front end by findlib package (D33) and
picks the fix up from there.

DATA-MODEL §3 states the precedence; `test_data_model.js` has two
queries whose result depends on it.

**Checked.** With the patched front end installed: each of the nine
chains of two set operations gives the rows of its SQL grouping written
with parentheses; the differential tests, with chains of up to three
operations, agree with SQLite; `test_data_model.js` 73 of 73; the other
suites, including the corpus's golden code, unchanged. `.v` files
touched: 0. `Admitted` / `admit.`: 0 / 0.

### D52. Differential tests against SQLite and alasql (Phase 5)

**Problem.** The brief asks for differential tests: a few hundred
`select`s, hand-written and generated, run on dbcert and on SQLite
(better-sqlite3), and on alasql where its semantics agrees. Every
mismatch is to be a glue bug or a documented difference, never patched
in the results.

**Decision.** `src/tests/test_differential.mjs`, with better-sqlite3
12.11.1 (SQLite 3.53.2) and alasql 4.23.5 as development dependencies in
`src/tests/package.json`, beside fast-check, outside the dbcert package;
`make -C src test-differential` (`QUERIES=` generated queries, 300 by
default, from `SEED=`).

* **Queries.** 91 hand-written, and generated ones from a seeded
  generator over DATA-MODEL §3: joins, subqueries in `from` and
  correlated ones in conditions, `in` and `not in` on one or two
  columns, `exists`, `any` and `all`, NULL literals and three-valued
  logic, `+`, `-`, `*` and unary minus, `group by` and `having` with
  `count`, `sum`, `avg` and `max`, `exists` subqueries in `having` whose
  own `having` aggregates the enclosing query's columns (an aggregate of
  the enclosing query, over its group, as in SQL), and `union`, `intersect` and
  `except`, chained up to three with SQL's parentheses and some
  redundant ones. Of the 400 queries of one run, 92 have a set
  operation (37 two or more), 81 a `group by`, 82 `any` or `all`, 10 an
  aggregate of the enclosing query's columns. Every
  column is qualified by a unique alias, so that scoping is not in
  question. Each query runs on three databases: fixed tables with NULLs
  in every column and duplicate rows, and random ones with and without
  NULLs (the hand-written ones: fixed with and without NULLs, and empty).
  About 60% of the comparisons have rows.
* **Models.** Where dbcert differs from SQL, which DATA-MODEL §4
  documents, SQLite runs a model of the query rather than the query:
  `count(e)` becomes `count(*)`; `sum(e)` and `max(e)` become
  `coalesce(..., 0)`; `avg(e)` becomes `coalesce(sum(e), 0) / count(*)`,
  integer division rounding toward 0 as Coq's `Z.quot` (for an aggregate
  of the enclosing query's columns, `count(coalesce(e, 0))` in place of
  `count(*)`, which would count the subquery's rows); an aggregate
  without `group by` gets `group by null having count(*) > 0`, so no
  row over no input; `union` becomes `union all`; `intersect` and
  `except` become their `all` forms, written with `row_number()`, NULLs
  matching NULLs; `in` on a tuple becomes the verified semantics'
  comparison (below). SQLite has no `any` and `all`, which are written
  out with `exists`, keeping SQL's three-valued logic. The models come
  from the documentation and the Coq definitions, never from dbcert's
  output, and each names its §4 row.
* **alasql** runs a query's SQLite model on the tables without NULLs,
  unless the model uses what alasql does not share with SQL: integer
  division, `row_number()`, the `case` over correlated `exists` of the
  `any`/`all` and tuple-`in` models, `group by` a constant, or a NULL
  literal (alasql's logic is two-valued: `not (a = null)` holds); nor
  the `select * from (...)` around a chained set operation, inside which
  alasql cannot see the enclosing query's columns; nor an aggregate of
  the enclosing query's columns (below). That leaves 212 of the default
  run's comparisons.
* **alasql's bugs.** Two open alasql issues are cases where dbcert, and
  SQLite, give SQL's result and alasql does not, so alasql is not
  trusted there. [AlaSQL#1414](https://github.com/AlaSQL/alasql/issues/1414):
  `a not in (select b ...)` holds for `a = 1` when the subquery's only
  row is NULL, where SQL makes it UNKNOWN; alasql never gets a table
  with a NULL, so never meets it. [AlaSQL#1416](https://github.com/AlaSQL/alasql/issues/1416):
  in `select a1 from t1 group by a1 having exists (select a2 from t2
  group by a2 having sum(1 + 0 * b1) = 2)`, `sum(1 + 0 * b1)` only
  has columns of `t1`, so it is an aggregate of the enclosing query,
  over the group of `a1`, and the answer is the `a1` with two rows;
  alasql takes it over the subquery's group and answers `[]`. Both are
  hand-written queries here, on our tables, compared with SQLite; with
  alasql's skip for the second removed, its two hand-written queries
  fail against alasql, as the issue says.
* The generator leaves out the four refusals below, so that a run tests
  results rather than finding the same refusals again.

**What they found.** No bug in dbcert's own glue: the library's
encoding and decoding, the parameters and the marshalling agree with
SQLite throughout. Everything else they found was outside it:

* three bugs in Q*cert's JavaScript runtime, which made `intersect`
  and `except` depend on the order of their input and drop or keep
  duplicates wrongly, and `max` return the number 0; fixed upstream
  (D50);
* SQLToNRACert's parser grouping chains of set operations to the right;
  fixed upstream (D51);
* `(a, b) in (select ...)` with a NULL: the verified semantics
  (`Sql_In` in SQLFormalSemantics' `Formula.v`) makes the comparison
  with a row UNKNOWN when either side has a NULL and they are not
  identical, even when another column already differs, where SQL makes
  it FALSE; so `not in` drops rows SQL keeps. A semantic difference, now
  a row of DATA-MODEL §4, and modelled;
* `max` of a group that is NULL in every row is 0, a §4 row that was
  missing (D50);
* four refusals whose message does not name the construct, now in
  DATA-MODEL §3: a table aliased by its own name (`from t t`, refused by
  the verified `well_formed_q`); `null + e`, `null - e` and `-(null)` in
  the select list (`is_translatable_q`); a bare `null` in the select
  list, typed as a boolean; and the condition `true` right before a `)`,
  a syntax error from a conflict in SQLToNRACert's grammar. All four are
  loud. Better messages, and the grammar conflict, are left for later.

**Checked.** With the patched runtime (D50) and front end (D51)
installed: the default run, 91 hand-written and 300 generated queries,
gives 1173 comparisons with SQLite, 693 of them with rows, and 212 with
alasql, all equal, in about two minutes on four busy cores (the run
before the aggregates of enclosing columns took 1 min 22 s on the same
machine at the same time, and 35 s idle). Seeds 1 to 3 with 300
generated queries also agree everywhere, with 8 to 14 comparisons each
of an aggregate of the enclosing query's columns; before those, seeds 1
to 8 with 400 or 500 did. `test_data_model.js` 81
of 81 (8 new: the four refusals, two queries next to them that
compile, and the tuple `in`). The other suites unchanged. `.v` files
touched: 0. `Admitted` / `admit.`: 0 / 0.

### D53. Continuous integration, and installing the chain with opam (Phase 5)

**Problem.** The brief asks for GitHub Actions: a cached opam switch,
the extraction, the js_of_ocaml build, the OCaml tests, and the
JavaScript tests in Node.js and in headless Chromium. Until now nothing
in the chain had been installed with opam: the session could not reach
the opam repositories (D1), so the opam files of the four repositories
were written but never exercised (D31). A workflow written blind would
have failed in ways nobody could see from here, since the Actions logs
are not readable from the session.

**Decision.** The session moved to an environment that reaches
`opam.ocaml.org`, and the workflow was dry-run step by step on a clean
opam 2.1.5 switch (OCaml 4.12.1) before being committed.

`.github/workflows/ci.yml` is one job on `ubuntu-24.04`, run on every
pull request and every push to `next`:

1. opam from apt, and Node.js 22 with npm's cache.
2. The switch, from the cache when it can. Its key is the OCaml version,
   `coq-dbcert.opam`, the workflow, and the commit each `pin-depends`
   branch points to (`git ls-remote`), so a push to one of the forks
   changes the key; the restore key then brings back the last switch and
   `opam install --deps-only` followed by `opam upgrade` rebuilds only
   the package that changed (checked: one new commit in SQLToNRACert
   recompiled SQLToNRACert alone).
3. A check that no `.v` file of `src/theories` contains `Admitted` or
   `admit`.
4. `make`, `make -C src test`; then TypeScript 6.0.2 and the test
   dependencies (`npm ci`, Chromium through Playwright), `make -C src js
   lib test-js`, `test-properties RUNS=1000`, `test-differential` and
   `test-browser`.

`src/tests/test_browser.mjs` is new: it serves `src/` over HTTP and loads
the library in Chromium (Playwright 1.63.0). Four checks: `dbcert.js`
defines the one global `dbcert`; a page without it gets the library's
message; the corpus programs and two of the library's own give the same
results as under Node.js; and under `script-src 'self'`, `exec` fails
with an `EvalError` while a precompiled query runs.

What the dry run found, and where each was fixed:

* **Q\*cert could not be installed from a git pin.** Dune copied
  `runtimes/assemblyscript/build/untouched.wasm`, which npm generates and
  git ignores; opam never runs npm. The WebAssembly backend became the
  optional package `coq-qcert-wasm`, and `coq-qcert` builds with a stub
  without it (mandel/qcert#5, one extraction directive changed, no
  definition). That also lifts Q\*cert's OCaml bound from < 4.13 to
  < 5.0.
* **No `coq_makefile` in a Rocq 9 switch.** `rocq-core` installs only
  `rocq`; `coq_makefile` and `coqc` come from the compatibility package
  `coq-core`, which nothing declares. All four repositories now call
  `rocq makefile` (and Q\*cert `rocq compile`): mandel/qcert#5,
  mandel/sqltonracert#4, mandel/SQLFormalSemantics#2 and #3, and
  `src/Makefile` here. The generated makefiles are identical apart from
  the command they record for regenerating themselves.
* **js_of_ocaml 6 renamed a global.** The solver picks js_of_ocaml 6.0.1,
  where `caml_fs_tmp` is `jsoo_fs_tmp`, and `test_lib.mjs`'s check that
  nothing is left in the global scope failed. `dbcertJS.ml` deletes both
  names.
* The `coq-released` opam repository is not needed (the Rocq 9 packages
  are in the default one), and `coq.inria.fr` now redirects to a host
  this environment does not reach.

The solver's choices on a clean switch: rocq-core 9.0.1, rocq-stdlib
9.1.0, js_of_ocaml 6.0.1. `coq-dbcert.opam` is unchanged.

**Checked.** On the clean switch, with coq-core removed and no
`untouched.wasm` anywhere, after the four upstream pull requests merged:
`opam install --deps-only ./coq-dbcert.opam` on the git pins built
Q\*cert (with the stub `Wasm_ast`), SQLFormalSemantics and SQLToNRACert,
and every step of the workflow then passed in 18 minutes on four busy
cores: `make`; `make -C src test` (25 and 185 checks); `test-js` (185,
41, 81, 38 and 16); `test-properties RUNS=1000` (11 and 10 properties);
`test-differential` (1173 comparisons with SQLite, 693 with rows, and
212 with alasql); `test-browser` (4). All with 0 failures. The same steps
had passed on path pins of the four branches before they were merged.
Separately, Q\*cert with its runtime built (`make -C tests
oql-tests-wasm`, `dune runtest runtimes/assemblyscript`) selects the real
backend. `.v` files touched: 0. `Admitted` / `admit.`: 0 / 0.

**The private forks (user's decision).** The first run on GitHub
stopped at the opam step: mandel/SQLFormalSemantics and
mandel/sqltonracert are private, and a workflow's own token reads only
its repository, so opam's `git fetch` of those pins asked for a user name
(the dry run had used the session's credentials). Of the two fixes,
making the mirrors public or giving the workflow a token, the user chose
the token. It is the repository secret `FORKS_TOKEN`, a fine-grained
personal access token with read-only access to the contents of those two
repositories. Only the two steps that fetch the pins see it, through
git's environment configuration (`GIT_CONFIG_COUNT`, one `insteadOf` per
repository, checked to reach opam's `git fetch`), so it is not written to
`~/.gitconfig`, and the cached switch keeps the plain URLs (opam's
checkouts record the original `origin`). Without the secret the job
stops at once with a message that names it. The checkout is made with
`persist-credentials: false`: otherwise `actions/checkout` leaves the
workflow's own token in the checkout's git configuration as an
`http.extraheader` for every github.com URL, and the first run with the
secret set failed because `git ls-remote`, run in the checkout, sent
that token instead of `FORKS_TOKEN` and got "Repository not found". Pull requests from other
people's forks get no secrets, so CI cannot run for them; the token has
to be renewed when it expires.

The same change made the "Pinned commits" step strict. It had dropped
two kinds of entry from the cache key without a word: a pin `git
ls-remote` could not read (the private forks), and `dev-repo`, which its
pattern also matched. It now reads only `pin-depends` entries, as a
branch or a tag, and stops on one it cannot read. The actions moved to
versions that run on Node.js 24 (checkout and setup-node 6, cache 5), as
Node.js 20 is deprecated on the runners.

**Not done.** The workflow stays on OCaml 4.12.1, which is what was
dry-run under opam; 4.14.1 is what the development toolchain uses, and
moving CI to it is now possible. The first run on GitHub is the pull
request's own.

### D54. Port to Rocq 9.3

**Problem.** The user asked to move everything to Rocq 9.3. The latest
release is 9.3.1; its standard library is rocq-stdlib 9.2.0, which
accepts any Rocq from 9.1. Rocq 9.3 needs OCaml 4.14 or later and dune
3.21 or later.

**Decision.** A new opam switch (OCaml 4.14.2, Rocq 9.3.1, rocq-stdlib
9.2.0; the solver picks dune 3.25 and js_of_ocaml 6.5.0), the
repositories built in dependency order, each fixed in its proof scripts
only (no definition, lemma or theorem changes; no `Admitted`), and one
pull request per fork branch. The Rocq 9.1 to 9.3 changelogs were read
first; what broke:

* **`intuition` lost its `auto with *` fallback** (Rocq 9.2, rocq#21129).
  Rocq 9.0's solver tried `auto`, then `auto with *` with a deprecation
  warning. Q*cert has 2582 calls to `intuition` in 106 files; a build
  with a marker version of the solver counted about 380 that take the
  fallback, and SQLFormalSemantics another hundred. Rewriting each would
  be a large diff for the same proofs, so Q*cert and SQLFormalSemantics
  each get an `IntuitionCompat.v` that sets the hook
  `Tauto.intuition_solver` back to Rocq 9.0's definition, without the
  warning. Since Rocq 9.1 an Ltac redefinition persists through
  `Require`, so it is required from the one or two files every user of
  `intuition` depends on (checked against the dependency graphs), and it
  reaches SQLToNRACert through them. The alternative, `intuition (auto
  with *)` at each call that needs it, remains open if the hook is ever
  removed.
* **`dependent induction` generalizes less** (Rocq 9.3, rocq#22001): two
  Q*cert proof scripts use the induction hypotheses it now produces.
* **Hints must be references** (Rocq 9.3, rocq#21833): in
  SQLFormalSemantics, `Hint Resolve (Oeset.compare_eq_refl Elt)` names
  the lemma instead, and unification finds the ordered set.
* **A second `Proof` is an error** (Rocq 9.3, rocq#21865): two removed in
  SQLFormalSemantics.
* **The plugin API:** `Evd.univ_entry ~poly` takes a `PolyFlags.t`;
  SQLToNRACert's plugin passes `PolyFlags.default`, the monomorphic flags
  that `false` meant.
* The tracked `src/Makefile` of SQLFormalSemantics and SQLToNRACert is
  what Rocq 9.3's `rocq makefile` generates.

JsAst v4.0.0 and dbcert's own theories build unchanged.
`coq-dbcert.opam` and the three forks require Rocq 9.3 (`>= 9.3.0 &
< 9.4~`), and CI moves to OCaml 4.14.2.

One consequence: Q*cert's optional WebAssembly backend (D53) cannot be
installed with Rocq 9.3. Its `wasm` 1.0.1 library requires OCaml < 4.13,
because its build makes OCaml 4.13's new `missing-mli` warning an error.
Moving the backend to `wasm` 2.x is left for later; dbcert does not use
it.

**Checked.** On the new switch, each repository from a clean build:
Q*cert's 461 Coq files and its opam build steps (`make configure`, `make
coq-qcert`, `dune build -p coq-qcert`); SQLFormalSemantics' 43 files on
both branches; SQLToNRACert's 25 files and its plugin; JsAst, Q*cert,
SQLFormalSemantics and SQLToNRACert installed through opam from the
ported branches. Then every step of dbcert's CI, with 0 failures: `make`;
`test` (25 and 185); `test-js` (185, 41, 81, 38, 16); `test-properties
RUNS=1000` (11 and 10); `test-differential` (1173 comparisons with
SQLite, 693 with rows, 212 with alasql); `test-browser` (4). The golden
files are unchanged, so the generated code is the same. `.v` files of
dbcert touched: 0. `Admitted` / `admit.`: 0 / 0.

### D55. The npm package (Phase 6)

**Problem.** The brief asks for the `dbcert` npm package, with "dual
ESM/CJS builds and TypeScript types", so that `import { DBCert } from
'dbcert'` works.

**Decision.** A `package.json` at the root of the repository, next to
`coq-dbcert.opam`, so that the package's files keep the paths they have
in a checkout and nothing is copied:

* **Name and version.** `dbcert`, which no npm package had on
  2026-12-18, at `0.1.0`. Publishing it, and its version, are the
  maintainers' decision: nothing here publishes.
* **One implementation for both module systems.** `exports["."]` is
  `src/lib/index.mjs` for `import` and for `require` alike: Node.js 22.12
  and later load an ES module with `require` (without a flag, and without
  a warning: checked on 22.23.5 and 24.22.3), so `engines` says `node
  >=22.12.0`. A second, CommonJS build was the alternative. It would be a
  second copy of the library, with its own `DBCert` and `SQLError`
  classes, so that an error thrown by one copy is not an `instanceof` the
  other's (the dual-package hazard), and a second build to maintain, from
  a source that uses `import.meta.url`, which CommonJS does not have.
  Bundlers read the ES module directly. Node.js 20, which loads an ES
  module with `require` from 20.19, reached its end of life in April
  2026 and is not tested, so it is not claimed.
* **Types.** `src/lib/index.d.mts`, which `tsc` writes, serves both:
  TypeScript (5.8 and later, with `module: nodenext`) knows that `require`
  loads ES modules.
* **The compiler.** `dbcert/compiler` is `src/dbcert.js`, the CommonJS
  module js_of_ocaml writes, with new declarations, `src/dbcert.d.ts`,
  for its six exports (`Compiler` from the library, and `compileSQL`,
  `compile` and `declare`). A bundler that builds the library for a
  browser imports it and passes it as `new DBCert({ compiler })`. It is
  imported whole: js_of_ocaml sets its properties at run time, so Node.js
  cannot tell them as named exports.
* **What is shipped.** `files` lists the compiler, the library,
  `src/runtime/loader.mjs`, which the library imports, their declarations
  and `DATA-MODEL.md`; npm adds `README.md` and `LICENSE`. 10 files,
  203.9 kB packed, 1.1 MB unpacked, and no dependency. Only `.`,
  `./compiler` and `./package.json` are exported, so the library is the
  package's interface. `src/runtime/queryExec.mjs` is the runtime of the
  command line's output (`node src/dbcertRun.js`), which the library does
  not use, and is not shipped.
* **Building.** The `prepack` script is `make -C src js lib`, so `npm
  pack` and `npm publish` ship what the sources build, from a checkout
  where `make` has run. `src/lib/.gitignore`, which named the two files
  `tsc` writes, moves into the root `.gitignore`: npm's `files` overrides
  the root `.gitignore`, as it does for `dbcert.js`, but not a nested one,
  which left `index.mjs` out of the tarball.

**Checked.** `make -C src test-package` (`src/tests/test_package.mjs`),
which CI now runs, packs the repository, installs the tarball in an empty
project in a temporary directory, and checks: the tarball's files;
`import` and `require` of `dbcert`, each running the README's example;
that both give the same classes; `dbcert/compiler` with `new DBCert({
compiler })`; that the package's other files cannot be imported; that
nothing writes to stderr; and that a TypeScript project, an ES module and
a CommonJS one, type-checks against the package with `strict`, and that
three wrong calls are type errors. 7 checks, 0 failures, on Node.js
22.23.5 and 24.22.3 with TypeScript 6.0.2. `.v` files touched: 0.
`Admitted` / `admit.`: 0 / 0.

### D56. The browser demo page (Phase 6)

**Problem.** The brief asks for "a browser demo page (SQL + JSON in,
result table out)".

**Decision.** `src/demo/index.html` and `src/demo/demo.mjs`, plain HTML
and an ES module with no dependency and no build step, next to what they
load: `../dbcert.js` with a `<script>` tag, as a page would, and
`../lib/index.mjs`. The page has three inputs, as the library has three
things to give it: CREATE TABLE statements (`db.exec`), the rows as JSON
(`db.tables`), and the SQL to run (`db.exec`), which may be INSERT,
UPDATE and DELETE statements before one query. It shows the query's
rows, NULL marked as such, or, after statements that change tables, the
count and the tables; an `SQLError` with the compiler's message; and,
for a query alone, the JavaScript the verified compiler produced
(`dbcert.compile`), so that what runs can be seen. Seven examples cover
`group by`, a join, a correlated `not exists`, NULL in a `where`, an
INSERT, an UPDATE then a query, and an unsupported construct (`like`).
The page says which part is not verified (INSERT, UPDATE and DELETE).

`demo.mjs` keeps the work in a function, `run`, that touches no page:
the page calls it, and the test calls it under Node.js for the
expected output.

It is not in the npm package, which is the library (D55); serving it is
a static file server on `src/` (README).

**Checked.** A fifth check in `src/tests/test_browser.mjs` opens the
page in headless Chromium, selects each example, and compares the result
tables (header and cells), the error message and the compiled code with
`run` under Node.js: 7 examples, 5 with rows, 1 that changes a table, 1
error. Looked at in light and dark mode and at a 390-pixel width.
`.v` files touched: 0. `Admitted` / `admit.`: 0 / 0.

### D57. The README's sections on what is verified, the SQL, size, and rebuilding (Phase 6)

**Problem.** The brief asks for README sections on what is verified and
what is not, the supported SQL subset, bundle size, and rebuilding from
the Rocq sources, updating the README rather than replacing it.

**What writing them found.** The README said that the verified part was
"the translation from SQLCoq ... to JavaScript: `sql_query_to_js`". The
theorem, `sql_query_to_imp_no_opt_is_sound`, is about
`sql_query_to_imp false`, which stops at Q*cert's ImpEJson: the last
step, `imp2JS`, which prints ImpEJson as JavaScript through JsAst, is
Q*cert's back end, which no theorem covers, and the optimizing path
(`-optim`) is not covered either. ARCHITECTURE.md (Phase 0) said so; the
README did not. The section now states the theorem, its hypotheses on
the database, what it does not cover, and its axioms, and `imp2JS` is in
the list of what is trusted.

**Decision.**

* **What is verified.** The theorem in words; what it does not cover;
  its axioms, from `Print Assumptions`, which a new target, `make -C src
  assumptions`, prints: 105 names, 93 of them opaque parameters realized
  at extraction and 12 propositions (5 from Rocq's standard library, 3
  equality specifications in Q*cert, 3 statements about floats in
  SQLToNRACert's `AxiomFloat.v` and dbcert's `FAAC`, which is false for
  IEEE floats and confined by `AxiomFloat.v` to `sum` and `avg` on
  floats, which dbcert's SQL cannot express). The existing list of what
  is trusted stays, and a table says, file by file, what runs and its
  status.
* **The SQL dbcert accepts.** A summary of DATA-MODEL.md §1, §3 and §4,
  which stays the reference: each of its claims is a test. The summary's
  claims were checked against `dbcert.js` (the refusals of `join`, `order
  by` with and without `group by`, `min`, `distinct` and scalar
  subqueries; `sum` and `max` of only NULLs).
* **Size and speed.** Measured: `dbcert.js` is 960 kB, 176 kB with gzip
  -9 and 137 kB with brotli (Phase 2's 1.12 MB was with js_of_ocaml 5.6
  and Rocq 8.x's extraction); the library 25.5 kB, 7.3 kB gzipped;
  loading the compiler about 25 ms; compiling one of `unit.sql`'s 49
  queries 6.7 ms at the median and 33 ms at most; their JavaScript 6 kB to
  227 kB, 32 kB at the median, the size to watch (D36).
* **Rebuilding from the Rocq sources.** What is generated from what, by
  which command; the commands from a clean switch; how to check a
  rebuild (the golden files, `Admitted`, the assumptions); and how to
  build against a local checkout of a dependency.

**Checked.** `make -C src assumptions` on the Rocq 9.3 switch prints the
105 assumptions the section describes. No code changes but the
Makefile's new target. `.v` files touched: 0. `Admitted` / `admit.`:
0 / 0.

### D58. The upstream contributions, and the description for dbcert's maintainers (Phase 6)

**Problem.** The brief asks for a draft pull-request description for the
dbcert maintainers and, if any, the upstream patches with their
rationale. `upstream/` held ten patch files and a README written while
the Rocq 9.0 port was under way. Since then every patch had been merged
into a branch of a fork or mirror, several more changes had been made
there only as pull requests (the optional WebAssembly backend, `rocq
makefile`, Rocq 9.3), and the guard's results table compared against the
Rocq 9.0 port rather than against what upstream has.

**Decision.**

* `upstream/README.md` is organised by upstream repository. For each:
  the branch to propose, its upstream base, the size of the change, and
  each change with its fork pull request (or commit) and its rationale.
  The Rocq 9.0 rationale is kept as it was, under its repository. A
  section gives the order (Q\*cert, SQLFormalSemantics, SQLToNRACert,
  dbcert) and the `pin-depends` to move as each is merged.
* The patch files are removed. Each is merged into its fork's branch,
  which is what an upstream should be offered, and `git diff BASE
  BRANCH` gives the patch for one that takes patches; the README maps
  each old file to its pull request or commit. The history keeps them.
* `js_of_ocaml-utf8-surrogates.patch` was never proposed, and need not
  be: js_of_ocaml 6.1.0 fixed the bug (ocsigen/js_of_ocaml#2008, and the
  move to `TextEncoder` and `TextDecoder`). Checked with js_of_ocaml
  6.5.0, which CI uses: a probe program round-trips all 1 112 064 code
  points and gives each one's UTF-8 length. dbcert keeps its own
  conversion in `dbcertJS.ml`, because it refuses a lone surrogate where
  js_of_ocaml replaces it with U+FFFD (D49); its comment now says the
  js_of_ocaml bug is in releases before 6.1.0.
* The statement guard is run against the upstream bases. Two changes a
  port legitimately makes had no bucket and would have counted as
  statements: `Hint` commands (Rocq 9.3 requires a hint to be a
  reference, so SQLFormalSemantics names a lemma instead of applying it)
  and `Extract Constant` or `Extract Inductive` directives (Q\*cert's
  optional WebAssembly backend; dbcert's own extraction, D25 and D34).
  Each gets a bucket, compared with comments removed and only when the
  file differs in nothing else, and an added file holding only `Ltac`
  definitions (`IntuitionCompat.v`) counts as an Ltac body. Nine new
  self-test cases, among them one per bucket where a changed statement
  sits next to the hint or directive and must still be reported. The
  self-test now runs in CI.
* `upstream/dbcert-pull-request.md` is the description to propose
  mandel/dbcert `next` to dbcert/dbcert `main` with: what the library
  adds and that the command line is unchanged, what is verified and what
  is trusted, the proof obligations, the dependencies and their order, a
  review guide by phase and pull request, the checks, the known limits,
  and three questions only the maintainers can answer (the npm name and
  who publishes, whether to keep the history, the README).

**Results.** Against the upstream bases: Q\*cert 469 files, 0
statements; SQLFormalSemantics 43 files on each branch, 0; SQLToNRACert
25 files, 0; dbcert's `src/`, 1, the `query_imp` notation approved in
D29. `upstream/README.md` has the table by bucket. `.v` files touched:
0. `Admitted` / `admit.`: 0 / 0.

### D59. OCaml 5

**Problem.** The user asked whether dbcert can use OCaml 5.3 or later.
D54 put CI on OCaml 4.14.2 because `coq-qcert.opam` required OCaml
< 5.0. That bound was added with the Rocq 9 opam file (mandel/qcert#3) as
a precaution; OCaml 5 had never been tried. Rocq 9.3.1 accepts OCaml
4.14 and later, and the current OCaml releases are 5.3.0, 5.4.x and
5.5.2.

**Tried.** A clean opam switch with OCaml 5.5.2, Rocq 9.3.1 and
rocq-stdlib 9.2.0, with Q*cert's `next` minus that one bound: `rocq-jsast`
v4.0.0, `coq-qcert`, `coq-sqlformalsemantics` (`next-with-floats`) and
`coq-sqltonracert` (`next`) all install, with no other change. dbcert's
own build then failed at the last step, linking the native command line:
`src/Makefile` passed `-cclib -lunix`, a flag from the original import,
and OCaml 5 moved `libunix.a` into `lib/ocaml/unix/`, where the linker's
`-l` does not look.

**Decision.**

* Q*cert drops the upper bound (mandel/qcert#7). Its lower bound and
  the optional `coq-qcert-wasm`'s `< 4.13` are unchanged.
* `src/Makefile` drops `-cclib -lunix`. dbcert's own code does not use
  `Unix`; `calendar` and `coq-qcert` require the `unix` library, and
  findlib links it, with its C stubs, on both OCaml 4 and 5.
* CI moves to OCaml 5.5.2, the latest release, and the README says that
  4.14.2 and 5.5.2 both work and recommends 5.5.2. One version in CI
  keeps the cache and the run time as they are; 4.14 stays supported
  because nothing in the chain needs OCaml 5.

**Checked.** On OCaml 5.5.2, every CI step from a clean tree: `make`;
`test` (25 and 185); `test-js` (185, 41, 81, 38, 16); `test-properties
RUNS=1000` (11 and 10); `test-differential` (1173 comparisons with
SQLite, 693 with rows, 212 with alasql); `test-browser` (4), all with 0
failures and the golden files unchanged, so the generated code is the
same. On OCaml 4.14.2, without `-lunix`: `make`, `test` and `test-js`,
with the same counts. `.v` files touched: 0.

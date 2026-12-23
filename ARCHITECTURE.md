# DBCert architecture map (Phase 0 baseline)

This document maps the SQL-to-JavaScript pipeline that `dbcert` drives, with
file paths and entry-point names, and separates extracted (Rocq/Coq-generated)
OCaml from hand-written OCaml and JavaScript.

Status of the sources this map was built from (see DECISIONS.md, D1):

| Repository | Pin used by `coq-dbcert.opam` | Read at |
|---|---|---|
| dbcert (this repo) | `main` | 74641df |
| Q*cert `coq-qcert` | `github.com/querycert/qcert` tag `v2.1.1` | v2.1.1 (and `master` e112de6 for comparison) |
| JsAst `coq-jsast` | opam `coq-jsast.2.0.0` (`github.com/querycert/jsast`) | v2.0.0 (and v3.0.0, v4.0.0) |
| SQLFormalSemantics `coq-sqlformalsemantics` | framagit `with-floats` | `mandel/sqlformalsemantics` branch `with-floats` @ ed00030 |
| SQLToNRACert `coq-sqltonracert` | framagit `main` | `mandel/sqltonracert` branch `main` @ 7d64ca2 |

The two FormalData repositories are read through the GitHub mirrors under
`mandel/`, because `framagit.org` is not reachable from this environment
(DECISIONS.md, D1). Everything below is read from sources; nothing is
inferred.

## 1. Pipeline

```
SQL text
  │  (a) lexer/parser                 OCaml, unverified   [SQLToNRACert plugin]
  ▼
Sql_ast.SQL_Create / SQL_Query  (and, for the library only, `?` and
  │                                SQL_Insert / SQL_Update / SQL_Delete)
  │  (a') bind `?`; plan DML as a     OCaml, unverified   [dbcert: src/extraction/sql_prepare.ml]
  │       query over the table        (library only, D47)
  ▼
  │  (b) name resolution + typing     OCaml, unverified   [SQLToNRACert plugin: ToCoq]
  ▼
ToCoq.sql_query  (typed "SQLCoq" AST, OCaml side)
  │  (b') reject what the semantics   OCaml, unverified,  [dbcert: src/extraction/sql_check.ml]
  │       leaves undefined            can only reject
  │  (c) marshal to extracted types   OCaml, unverified   [dbcert: src/extraction/sql_compiler.ml]
  ▼
Sql_query_to_js.sql_query0  (extracted SQLCoq AST)
  │  (on a refusal by (a), (b) or (d): sql_explain.ml names the construct at fault)
  │  (d) ToEJson.sql_query_to_js      extracted, VERIFIED up to ImpEJson  [dbcert: src/theories/ToEJson.v]
  │      ├─ weak_well_formed_q                       [SQLFS]        (inferred)
  │      ├─ sql_query_to_alg   (SQLCoq → SQLAlg)     [SQLFS SqlAlgebra]
  │      ├─ query_optim        (SQLAlg → SQLAlg)     [SQLFS/SQLToNRACert]
  │      ├─ is_translatable_q, well_formed_q, more_well_formed_q
  │      ├─ query_to_nraenv_top (SQLAlg → NRAᵉ)      [SQLToNRACert QueryToNRAEnv]
  │      ├─ Q*cert driver  NRAᵉ → NNRC → NNRS → NNRSimp → ImpData → ImpEJson
  │      │                                            [qcert: compiler/core/Driver/CompCustom.v,
  │      │                                             compile_nraenv_to_imp_ejson_verified]
  │      └─ imp2JS: ImpEJson → JsAst → JavaScript     [qcert, NOT covered by the theorem]
  ▼
JavaScript source text  (function `query(constants)`)
  │  (e) prepend runtime, append `module.exports`  OCaml, unverified [dbcert: src/extraction/dbcert.ml]
  ▼
<query>.js  (=  qcert-runtime*.js  ++  generated query  ++  exports)
  │  (f) node src/dbcertRun.js <query>.js <db>.json        JS, unverified
  │      inputDB / queryExec / outputTable                 [dbcert: src/runtime/queryExec.mjs]
  ▼
JSON rows
```

### (a) Lexing and parsing (SQLToNRACert, hand-written OCaml)

All in `sqltonracert/src/plugins/`:

* `sql_parser/sql_lexer.mll` (ocamllex) and `sql_parser/sql_parser.mly`
  (menhir, start symbol `line : Sql_ast.sql_line`).
* Surface AST `sql_parser/sql_ast.ml`: `sql_line = SQL_Create | SQL_Query |
  SQL_Insert`, plus `sql_query`, `sql_formula`, `from_item`, `from_atom`,
  `aggregate_term`, `funterm`, `grpby_item`, `order_by`, `sql_create`,
  `sql_insert`.
* dbcert calls `Sql_parser.line Sql_lexer.token` on a `Lexing.lexbuf`
  (`src/extraction/dbcert.ml:43`) and matches `Sql_ast.SQL_Create` /
  `Sql_ast.SQL_Query` (`src/extraction/dbcert.ml:45-46`).
* Keywords accepted by the lexer: `all and any as asc avg bool boolean
  count create desc distinct except exists false foreign from having in
  insert int integer intersect into key like max min not null or primary
  references select sum table text true union values varchar where`.
  Operator precedence follows PostgreSQL (`sql_parser.mly:25-31`).
* Note that the grammar accepts `INSERT`, `ORDER BY` and `DISTINCT`, which
  the SQLCoq translation in `toCoq.ml` does not necessarily carry through;
  the exact accepted subset has to be established by testing, not by
  reading the grammar alone (Phase 3, DATA-MODEL.md).

### (b) Name resolution and typing (SQLToNRACert, hand-written OCaml)

`sqltonracert/src/plugins/sql_parser/toCoq.ml` (455 lines):

* `ToCoq.tables : (relname, typed_aname list) Hashtbl.t` collects
  `CREATE TABLE` schemas; `ToCoq.create_table` fills it.
* `ToCoq.init_context : unit -> context` where
  `context = context_tables * context_aggterms * context_relnames`;
  `ToCoq.select : context -> Sql_ast.sql_query -> ToCoq.sql_query` is the
  typing/elaboration pass (`toCoq.ml:368`), built on
  `sql_query_to_coq` (`toCoq.ml:264`), `sql_formula_to_coq`,
  `from_item_to_coq`, `aggregate_term_to_coq`.
* `ToCoq.string_of_sql_query` (`toCoq.ml:378`) is the pretty-printer the
  CLI uses for its `SQLCoq query:` line.
* Types come from `plugins/common/basics.ml`
  (`coltype = TInt | TString | TBool | TDouble`,
  `value = VNull | VString | VInt | VBool | VFloat`,
  `typed_attribute_name = (relname option * aname) * coltype`) and
  `plugins/common/coq_sql_algebra.ml` (`funterm`, `aggterm`, `select`,
  `sql_formula`).

**The front end is Coq-free OCaml.** `plugins_datacert.mlpack` packs
thirteen modules. Only two of them touch Coq's OCaml API:
`common/utils_coq.ml` (builds Coq terms via `Coqlib.lib_ref` / `UnivGen`)
and `sql_parser/g_sql_parser.mlg` (the `Parse_sql` vernacular command, used
only by `plugins/sql_parser/Test.v`). The modules dbcert actually needs —
`Utils`, `Basics`, `Sqlcontext`, `Coq_sql_algebra`, `Sql_ast`, `Sql_parser`,
`Sql_lexer`, `ToCoq` — form a closed, Coq-independent subgraph. That is why
`src/Makefile` linking Coq's `kernel`/`vernac`/`stm` libraries
(`src/Makefile:31,36`) is an artefact of packaging, not a real dependency,
and why splitting the pack into a plain OCaml library plus a thin Coq
plugin is a small upstream change (DECISIONS.md, D3).

### (b') Rejecting what the verified semantics leaves undefined (dbcert, hand-written)

`src/extraction/sql_check.ml`, called by `Dbcert_lib.compile_query`
between `ToCoq.select` and the marshalling. It types every term of the
SQLCoq query (with the `null` literal fitting any type) and rejects, with
a message naming the construct:

* operators on argument types for which SQLToNRACert's translation is a
  placeholder: UNKNOWN for a predicate (`predicate_to_nraenv_bin`'s last
  cases, `jsql/formula/TnullFN.v`), NULL or 0 for arithmetic and
  aggregates (`jsql/term/TnullFTN.v`, `TnullATN.v`);
* `like`, which has no definition at all;
* set operations and `in` whose two sides the front end names
  differently: `ToCoq` renames with `string_of_attribute_name` (`t_a`)
  where the marshalling joins table and column with `.` (`t.a`), so
  `table t union table t` returned no row (DECISIONS D41);
* a column name used with two types in one record: the columns of a
  table; the columns of the `from` items of a `select`, whose product is
  also the slice of the environment; the columns of a select list. The
  extraction of `TnullTD.attribute_to_string` drops the type from field
  names, which is harmless only without this; dbcert relies on this check
  for the results of what it runs. Nested queries share no record: the
  environment nests their slices (`jsql/env/EnvToNRAEnv.v`).

It returns `Ok ()` or an error and never rewrites the query.

### Explaining a refusal (dbcert, hand-written)

`src/extraction/sql_explain.ml` writes the message when something
refuses the SQL text:

* the lexer and the parser, called through `Dbcert_lib.statements`,
  which records where each token starts: the message gives the line and
  column, the token, and a hint for a known cause (upper-case keywords,
  `group  by`, `''` in a string, words such as `limit` or `join` the
  grammar lacks). A text that ends inside a statement, which the lexer's
  end of file used to end silently, is an error of its own;
* `ToCoq`, whose `Failure`s it rewords and whose `Not_found` and
  `Invalid_argument` it explains;
* the verified compiler's four checks (`weak_well_formed_q`,
  `is_translatable_q`, `well_formed_q`, `more_well_formed_q`), whose
  result carries only the refused query in SQL algebra.

For the last two it walks the query as written (`Sql_ast`), with the
items of each `from` in scope, and reports the first cause it finds: an
unknown table, column or qualifier; a table referred to by its name
though aliased; a subquery's column without `as` (the front end renames
it); an alias reused by a subquery; a column neither grouped nor
aggregated; `group by` on an expression; two result columns with the
same name; set operations with different numbers of columns. It runs only
after a refusal, so it cannot change what compiles; when it finds no
cause, the message names the check that refused the query and prints
the SQLCoq query. `tests/test_compile_sql.ml` checks that it blames
nothing in any query that compiles (D44).


`src/extraction/sql_compiler.ml`:

* `sql_query_to_extracted : ToCoq.sql_query -> relname sql_query0` and
  `schema_to_extracted : schema -> relname -> attribute Fset.set` are the two
  values handed to the verified function.
* Attribute names become `Attr_Z | Attr_string | Attr_bool | Attr_float`
  (typed names; the extraction of `TnullTD.attribute_to_string` strips the
  type again, `src/extraction/SQLJSExtraction.v`; see (b') for the check
  this relies on).
* `NULL` is encoded as `NullValues.Value_bool None` regardless of type
  (`src/extraction/sql_compiler.ml:78`).
* Comparison predicates are normalised to `<`, `<=`, `=`, `<>`: `>` and `>=`
  are rewritten to `<`/`<=` with the argument list reversed
  (`src/extraction/sql_compiler.ml:55-70`). `Sql_Quant` passes its
  predicate through unchanged (`src/extraction/sql_compiler.ml:144-148`);
  the verified `predicate_to_nraenv_bin` defines `>` and `>=` on integers
  directly, and `tests/test_data_model.js` checks `>` and `>=` under
  `all`.
* Several `Obj.magic` casts bridge OCaml types and extracted module types.

### (d) The verified core (extracted)

`src/theories/ToEJson.v` (compiled with `-R . DBCert`):

* `sql_query_to_imp (opt:bool) qsql : result` — the checked pipeline up to
  `Q_imp_ejson`. Result constructors: `Success js | SuccessUpToImp q |
  Not_weak_well_formed_sqlcoq | Not_translatable_sqlalg q |
  Not_well_formed_sqlalg q | Not_more_well_formed_sqlalg q |
  Compilation_nra_js_failed`.
* `sql_query_to_js (opt:bool) qsql` — `sql_query_to_imp` followed by
  `imp2JS` (`compile_from_source_target ... L_imp_ejson L_javascript`).
* `sql_query_to_nra` — debug entry returning `(SQLAlg, NRAᵉ, optimised NRAᵉ)`.
* **Theorem** `sql_query_to_imp_no_opt_is_sound`: for `opt = false`, the
  ImpEJson program evaluates (via `imp_ejson_eval_top`) to a bag that is a
  permutation of `eval_sql_query` (SQLFS semantics, three-valued logic
  `Bool3.unknown3`, `contains_nulls`), for well-sorted, well-typed and
  complete instances.
* Not covered by the theorem: (1) `opt = true` (the `nraenv2imp_opt` path
  runs Q*cert's NRAᵉ/NNRC/NNRSimp optimisers through the generic driver),
  (2) `imp2JS` (ImpEJson → JsAst → JavaScript text, Q*cert's unverified
  back end), (3) the JS runtime that implements the ImpEJson operators.
* `Axiom FAAC : AxiomFloat.float_add_assoc_comm` instantiates the record
  declared in `sqltonracert/src/jsql/aux/AxiomFloat.v`, i.e. assumes float
  addition is associative and commutative. That file is explicit that this
  is **false** for IEEE arithmetic, and that its use is confined to the
  correctness of `sum` and `avg` on floats; the compiler's own correctness
  and the other aggregates, functions and predicates do not depend on it.
  The same file declares three further axioms it argues are valid but
  unprovable because the functions are only realised at extraction:
  `float_max_assoc`, `float_max_comm` and `float_of_int_pos`.

Extraction (`src/extraction/SQLJSExtraction.v`):

* `Extraction "extraction/sql_query_to_js.ml" ToEJson.sql_query_to_js ToEJson.sql_query_to_nra`
  produces `src/extraction/sql_query_to_js.ml{,i}` (git-ignored, generated).
* Number representation: `ExtrOcamlNatInt` and `ExtrOcamlZInt` map `nat` and
  `Z` to OCaml native `int`; Q*cert's `ExtrOcamlFloatNatIntZInt` maps
  `PrimFloat.float` to OCaml `float`. Strings are `char list`
  (`ExtrOcamlString`). **No Zarith.** Consequences are in DECISIONS.md (D2).

SQLFormalSemantics modules on the verified path (`with-floats`, `src/`):

| Role | File | Entry point |
|---|---|---|
| SQLCoq syntax and semantics | `data/sql/Sql.v` | `eval_sql_query` (`Sql.v:672`) |
| SQLCoq → SQLAlg | `data/sql/SqlAlgebra.v` | `sql_query_to_alg` (`SqlAlgebra.v:544`), sound by `sql_query_to_alg_is_sound` (`SqlAlgebra.v:1320`) |
| Well-formedness check | `data/sql/SqlAlgebra.v` | `weak_well_formed_q` (`SqlAlgebra.v:634`), `well_formed_q` (`SqlAlgebra.v:3167`) |
| Algebraic optimiser | `data/sql/SqlAlgebra.v` | `query_optim` (`SqlAlgebra.v:3463`), sound by `query_optim_is_sound` (`SqlAlgebra.v:3781`) |
| Three-valued logic | `logic/Bool3.v` | `unknown3` |
| Values, tuples, instances | `data/proof_of_concept/{Values,TuplesImpl,GenericInstance,SqlSyntax}.v` | — |
| Sets and bags | `common/sets/{FiniteSet,FiniteBag,FiniteCollection}.v` | `Fset`, `Febag` |

SQLToNRACert modules on the verified path (`main`, `src/jsql/`):

| Role | File | Entry point |
|---|---|---|
| SQLAlg → NRAᵉ | `query/QueryToNRAEnv.v` | `query_to_nraenv_top` (`QueryToNRAEnv.v:3114`), sound by `query_to_nraenv_top_is_sound` (`QueryToNRAEnv.v:3116`) |
| Translatability / well-formedness | `query/QueryToNRAEnv.v` | `is_translatable_q` (`:477`), `more_well_formed_q` (`:1459`) |
| Formulas | `formula/FormulaToNRAEnv.v` | — |
| Instances → NRAᵉ bindings | `instance/InstanceToNRAEnv.v` | `instance_to_bindings` (`:44`), `well_sorted_instance` (`:49`) |
| Tuple/value model instantiation | `data/TnullTD.v`, `query/TnullQN.v`, `term/Tnull*.v`, `env/TnullEN.v` | the `TNull` instance used by dbcert |
| Float axioms | `aux/AxiomFloat.v` | `float_max_assoc`, `float_max_comm`, `float_of_int_pos`, record `float_add_assoc_comm` |

Q*cert modules on the verified path (tag `v2.1.1`, `compiler/core/`):

| Stage | File | Entry point |
|---|---|---|
| Driver (verified path) | `Driver/CompCustom.v` | `compile_nraenv_to_imp_ejson_verified` |
| Driver (generic path, optimisers) | `Driver/CompDriver.v` | `compile_from_source_target`, `driver_of_path` |
| Correctness of the driver | `Driver/CompCorrectness.v` | `nraenv_to_imp_ejson_correct`, `compile_with_correct_driver_preserves_eval` |
| NRAᵉ → NNRC | `Translation/Lang/NRAEnvtoNNRC.v` | `nraenv_to_nnrc_top` |
| NNRC → NNRS | `Translation/Lang/NNRCtoNNRS.v` | `nnrc_to_nnrs_top` |
| NNRS → NNRSimp | `Translation/Lang/NNRStoNNRSimp.v` | `nnrs_to_nnrs_imp_top` |
| NNRSimp → ImpData | `Translation/Lang/NNRSimptoImpData.v` | `nnrs_imp_to_imp_data_top` |
| ImpData → ImpEJson | `Translation/Lang/ImpDatatoImpEJson.v` | `imp_data_to_imp_ejson` |
| ImpEJson → JsAst (unverified) | `Translation/Lang/ImpEJsontoJavaScriptAst.v` | `imp_ejson_to_js_ast` |
| JsAst → JS text (unverified) | `Translation/Lang/JavaScriptAsttoJavaScript.v` | `js_ast_to_js_top` |
| JS AST definition | JsAst repo, `coq/JsSyntax.v`, `coq/JsNumber.v` (v2.0.0) | — |
| Enhanced model used by dbcert | `Compiler/Enhanced/EnhancedCompiler.v` | `EnhancedCompiler.QDriver.*` |
| Q*cert extraction (its own OCaml lib) | `compiler/extraction/QcertExtraction.v` → `core.ml` | library `qcert_lib` (`compiler/dune`) |

### (e) Library and CLI driver (dbcert, hand-written)

`src/extraction/dbcert_lib.mli` is the compiler as a function:
`compile_sql : ?optim:bool -> string -> (string, error) result` and
`compile_all : ?optim:bool -> ?debug:bool -> string -> (query_result list, error) result`.
It performs no I/O, so it can be linked into a js_of_ocaml build. A query
is typed against the CREATE TABLE statements preceding it in the same
string. `optim` defaults to `false`, the setting the soundness theorem
covers. `error` mirrors `ToEJson.v`'s `result` constructor for
constructor, with lexing, syntax and arity errors added.

`src/extraction/dbcert.ml` is the command line interface and nothing more:
argument parsing (`-output`, `-link`, `-optim`, `-verbose`), reading the
input file, and writing `<base>[_<n>].js` with `Util.make_file`
(`qcert/compiler/extraction/util.ml:100`). With `-link` it prepends
`Dbcert_lib.runtime`, which is `qcert/compiler/lib/js_runtime.ml`, a string
literal generated from `qcert/runtimes/javascript/qcert-runtime-{core,tostring,sql-date,uri}.js`
(25 KB). It always appends `Dbcert_lib.module_exports`,
`module.exports = { query };`.

The pretty-printers in `src/extraction/sql_compiler.ml` write into a
`Buffer.t`, not an `out_channel`, so that nothing on the compiling path
does I/O; `string_of_query` and `string_of_nra` render them.

`src/tests/test_compile_sql.ml` compiles the whole corpus through the
library and compares it with the golden files the command line interface
produced, which keeps the two from drifting apart. `make test` runs it and
then `src/tests/run-golden.sh`.

`src/extraction/dbcertJS.ml` is the entry point of the js_of_ocaml build
(Phase 2, DECISIONS D35): it exports `compileSQL`, `compile` (Phase 4,
D42: the code with the result's columns and the schema), `parse` and
`prepare` (D47: the statements and placeholders of a text, and one
statement bound and compiled, or planned) and `runtime`. It
replaces a stale file of the same name from the initial import.
`example.ml` is still stale (it references a `Compiler` module and an older
`sql_query_to_js` signature and is not in `MLFILES`).

### (f) Runtime and runner (dbcert, hand-written JavaScript)

* `src/runtime/queryExec.mjs`, an ES module with no globals and no Node.js
  API (Phase 3, D37): `inputDB(db)` boxes every table as
  `{ $coll: rows, $length: n }` and every cell as `{ $left: v }` (non-null)
  or `{ $right: null }` (NULL), with column keys prefixed `table.column`.
  `outputTable` unboxes `$left/$right` and renames each output column to the
  text after its last `_`. `queryExec(query, db) = outputTable(query(inputDB(db)))`.
* `src/runtime/loader.mjs` (Phase 3, D38): `loadQuery(code, runtime)`
  evaluates compiled text with `new Function`; `moduleSource(code,
  runtime)` writes it as an ES module instead, the precompiled mode, the
  same text as `dbcert -esm`.
* `src/dbcertRun.js`: Node CLI, loads the compiled query (`require` for
  `-link` output, `import` for `-esm` output), imports `queryExec.mjs` and
  prints `JSON.stringify(queryExec(query, db))`.
* Runtime data model (from `qcert-runtime-core.js` at v2.1.1): integers are
  boxed `{ $nat: n }` (JS number), floats are bare JS numbers, strings are JS
  strings, collections `{ $coll, $length }`, sums `{ $left }`/`{ $right }`,
  records are plain objects. Q*cert `master` later switched `$nat` to
  `BigInt` (commit 25b2b61e), which is a runtime data-model change relative
  to the pinned v2.1.1.

### (g) The library (dbcert, hand-written TypeScript)

`src/lib/index.mts` (Phase 4, D43), built with `tsc -p src/lib` into
`index.mjs` and `index.d.mts`. The `DBCert` class holds the schema and the
rows (`tables`). It never reads SQL text itself (D47). On each text it:

1. calls `parse` of `dbcert.js`, for the statements and their `?`;
2. for each statement but `create table`, calls `prepare` with the
   schema and the parameters, values tagged by type and table parameters
   as their inferred columns; it gets back a compiled query, or for
   INSERT, UPDATE and DELETE a plan (rows to add, or a compiled query
   that picks the rows to change and computes their values);
3. evaluates the code with `loadQuery`;
4. passes a proxy as the database, which checks and encodes a table, with
   typed NULLs, only when the compiled code reads it (`recDot`);
5. decodes the rows by the columns `prepare` reports, and applies a
   plan to `tables` (D46).

It imports only `runtime/loader.mjs` (typed by `runtime/loader.d.mts`),
not `queryExec.mjs`, whose encoding it replaces.

Two glue behaviours worth flagging now (to be handled in Phase 3/4, not in
the verified code):

1. `inputRow` used `row[column] ? {$left} : {$right}`, so `0`, `""` and
   `false` were marshalled as NULL. Fixed: only `null` and `undefined` are
   NULL now (D27, D32).
2. `outputRow` renames `count_b` to `b` (`column.split('_').pop()` in
   `src/runtime/queryExec.mjs`), so user column names containing `_` are
   mangled. Still open: the runtime cannot tell where to cut (D37).

## 2. Extracted vs hand-written OCaml

| Unit | Origin | Verified? |
|---|---|---|
| `src/extraction/sql_query_to_js.ml{,i}` (generated) | extracted from `ToEJson.v` + SQLFS + SQLToNRACert + Q*cert | proofs cover SQLCoq→ImpEJson (no optimisation) |
| `qcert_lib` (`qcert/_build/.../qcert_lib.cmxa`): `core.ml` | extracted from Q*cert | partially (see qcert's `CompCorrectness.v`) |
| `qcert_lib`: `compiler/lib/*.ml`, `compiler/extraction/{util,logger,sexp,...}.ml`, `js_runtime.ml` | hand-written | no |
| `Sql_frontend` (findlib `plugins_datacert.frontend`, D33): `Utils`, `Basics`, `Sqlcontext`, `Coq_sql_algebra`, `Sql_ast`, `Sql_parser`, `Sql_lexer`, `ToCoq`, `Sqlparser` | hand-written OCaml in SQLToNRACert, no Coq API; also packed in the plugin | no |
| `plugins_datacert.cmxa`: `Utils_coq`, `Basics_coq`, `Sqlparser_coq`, `G_sql_parser` | hand-written Coq plugin in SQLToNRACert (only these need Coq's OCaml API) | no |
| `src/extraction/sql_compiler.ml`, `src/extraction/sql_check.ml`, `src/extraction/sql_explain.ml`, `src/extraction/sql_prepare.ml`, `src/extraction/dbcert_lib.ml`, `src/extraction/dbcert.ml`, `src/extraction/dbcertJS.ml` | hand-written (dbcert) | no |
| `src/runtime/queryExec.mjs`, `src/runtime/loader.mjs`, `src/dbcertRun.js`, `src/lib/index.mts` | hand-written (dbcert) | no |
| `qcert/runtimes/javascript/qcert-runtime-*.js` | hand-written (qcert) | no |

## 3. Build graph (`src/Makefile`)

1. `_CoqProject` = `_CoqProject.base` (`-R . DBCert`, `theories/ToEJson.v`,
   `extraction/SQLJSExtraction.v`), `coq_makefile` → `Makefile.coq`.
2. `make -f Makefile.coq` compiles `ToEJson.v` against installed
   `Qcert`, `SQLFS`, `SQLToNRACert`, `JsAst` and runs the extraction, producing
   `extraction/sql_query_to_js.ml{,i}`.
3. `ocamlfind ocamlopt -rectypes -package calendar,uri,str,coq-qcert,...`
   compiles `sql_query_to_js.ml`, `sql_compiler.ml`, `sql_check.ml`, `sql_explain.ml`, `sql_prepare.ml`, `js_runtime.ml`,
   `dbcert_lib.ml`, `dbcert.ml` with `-open Qcert_lib` and
   `-open Sql_frontend`.
4. Link: `qcert_lib`, `coq-qcert.runtime.javascript` and
   `plugins_datacert.frontend` by findlib package name, and no Rocq library
   (since Phase 2, D33 and D34) → native executable `dbcert`.
5. `make install` copies `dbcert` next to `ocamlopt` in the opam switch.
6. `make test` builds `test_compile_sql` from the same objects minus
   `dbcert.cmx`, runs it, then runs `tests/run-golden.sh`.
7. `make js` compiles the same sources to bytecode, links them with
   `dbcertJS.ml` and runs js_of_ocaml → `dbcert.js`. `make test-js` does the
   same with `test_compile_sql.ml` and runs it under Node.js, then
   `tests/test_dbcert_js.js`, `tests/test_data_model.js`, the library's
   `tests/test_lib.mjs`, and `tests/test_corpus.mjs`, which holds the
   library to the golden files (D48). Three more suites need the npm
   development dependencies of `src/tests` (`npm ci --prefix tests`):
   `make test-properties` runs the marshalling's property tests (D49) and
   the runtime's against its Coq definitions (D50), and `make
   test-differential` compares results with SQLite and alasql (D52).

Dependencies of the JavaScript build: `str`, `unix` (through
`java_service.ml` in qcert, which dbcert does not use), `calendar`, `uri` (and through it
`bigstringaf`, whose JavaScript primitives are passed to js_of_ocaml).
Before Phase 2 it also took the whole of Rocq's OCaml libraries through the
plugin.

## 4. Test corpus (`src/tests/`)

* `simple/org{1..5}.sql` + `db1.json` / `db1big.json` (DBCert JSON with
  `{$nat: n}` integers); `org{3,4,5}ala.sql` + `db1ala.json` /
  `db1bigala.json` are the same queries written for alasql (`FROM ?`, plain
  JSON) — an existing alasql comparison set.
* `null/queries_null.sql` + `dbnull.json` (4 queries, expected results in
  comments), `nested/queries_nested.sql` + `dbnested.json` (11 queries).
* `unit.sql`: 60 statements exercising the accepted grammar, including
  comments on constructs that are *not* supported (GROUP BY on expressions,
  `IN` with the same alias on both sides).

## 5. Upstream versions observed

| Repo | Pinned | Current upstream |
|---|---|---|
| Q*cert | v2.1.1 (2021-09-10): Coq ≥ 8.11.0 < 8.13, OCaml ≥ 4.09.1, coq-jsast ≥ 2.0.0 | `master` e112de6 (2023-07-08): Coq ≥ 8.15 < 8.17, OCaml < 4.13, coq-jsast ≥ 3.0.0, `wasm` 1.0.1; 0 `Admitted` |
| JsAst | 2.0.0 (2020-07-29): Coq ≥ 8.11.2 | v4.0.0 (2026-02-27): `rocq-core`/`rocq-stdlib` ≥ 9.0, published as `rocq-jsast.4.0.0`; v3.0.0 (2022-05) added a toplevel module and BigInt literals |
| Coq | 8.11.2: OCaml ≥ 4.05 < 4.12 | Rocq 9.x |
| OCaml | 4.09.1 (package now lives in `ocaml/opam-repository-archive`, with `alt-signal-stack.patch` for glibc ≥ 2.34) | 5.x |
| js_of_ocaml | (qcert v2.1.1 builds `bin/qcertJS.js` with it) | 6.0.x accepts OCaml 4.08–4.14.2; `wasm_of_ocaml` 6.0.x needs OCaml ≥ 4.14 |

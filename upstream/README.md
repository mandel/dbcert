# Upstream patches

Changes that belong to a repository other than dbcert live here as patches
with their rationale, rather than being applied silently to a checkout.
Each patch is against the upstream commit named in its header.

| Patch | Upstream | Base | State |
|---|---|---|---|
| `qcert-rocq9-wip.patch` | `github.com/querycert/qcert` | `master` @ e112de6 | complete; merged into the `next` branch (formerly `qcert-master-e112de6d`) of the `mandel/qcert` fork ([mandel/qcert#1](https://github.com/mandel/qcert/pull/1)); not yet proposed to `querycert/qcert` |
| `sqlformalsemantics-rocq9.patch` | SQLFormalSemantics (mirror `mandel/sqlformalsemantics`) | `with-floats` @ ed00030 | complete; on the `next-with-floats` branch (formerly `rocq9-port`) of the mirror; [mandel/SQLFormalSemantics#1](https://github.com/mandel/SQLFormalSemantics/pull/1) closed unmerged, so `with-floats` stays as upstream. The same port applied to `master` is the `next` branch |
| `sqltonracert-rocq9.patch` | SQLToNRACert (mirror `mandel/sqltonracert`) | `main` @ 7d64ca2 | complete; on the `next` branch (formerly `rocq9-port`) of the mirror; [mandel/sqltonracert#1](https://github.com/mandel/sqltonracert/pull/1) closed unmerged, so `main` stays as upstream |
| `qcert-js-runtime-lib.patch` | Q*cert (fork `mandel/qcert`) | `next` (then `qcert-master-e112de6d`) @ 27555a6 | merged as [mandel/qcert#2](https://github.com/mandel/qcert/pull/2) (2026-12-14): installs the JavaScript runtime as `coq-qcert.runtime.javascript` |
| `qcert-opam-rocq9.patch` | Q*cert (fork `mandel/qcert`) | `next` (then `qcert-master-e112de6d`) @ 27555a6 | merged as [mandel/qcert#3](https://github.com/mandel/qcert/pull/3) (2026-12-14): `coq-qcert.opam` for Rocq 9 |
| `sqltonracert-frontend-lib.patch` | SQLToNRACert (mirror `mandel/sqltonracert`) | `next` @ 813165f | on `next` as fb6ff71 (2026-12-16): builds the nine Rocq-free front-end modules as the findlib package `plugins_datacert.frontend` (module `Sql_frontend`), in bytecode and native code, beside the unchanged plugin (DECISIONS D3, D33) |
| `js_of_ocaml-utf8-surrogates.patch` | js_of_ocaml (`ocsigen/js_of_ocaml`) | 5.6.0, `runtime/js/mlBytes.js` | not proposed; dbcert works around it in `dbcertJS.ml`. Its UTF-16/UTF-8 conversions are off by one at the surrogates: U+10FC00 to U+10FFFF lost going into OCaml, U+D7FF coming out (DECISIONS D49) |
| `qcert-js-bag-operations.patch` | Q*cert (fork `mandel/qcert`) | `next` @ 1ac2c58 | merged as [mandel/qcert#4](https://github.com/mandel/qcert/pull/4) (2026-12-17, 5855ec1 on `next`): fixes three bugs in the JavaScript runtime, `runtimes/javascript/runtime/qcert-runtime-core.js` only. `compare` is not a total order on objects with different fields, so `minus` and `min` (SQL's `except` and `intersect`) depended on the order of their input; `min` matched every left copy with the same right copy; `natMin`/`natMax` returned the number 0, not `0n`. dbcert's `test_runtime.mjs` and differential tests need it (DECISIONS D50) |
| `sqltonracert-parameters-dml.patch` | SQLToNRACert (mirror `mandel/sqltonracert`) | `next` @ fb6ff71 | merged as [mandel/sqltonracert#2](https://github.com/mandel/sqltonracert/pull/2) (2026-12-17, 6abd2d0 on `next`): the grammar reads `?` (a value, a table in FROM, `table ?`), UPDATE, DELETE and INSERT ... SELECT; the translation to Coq refuses them by name; no `.v` change (DECISIONS D47) |
| `sqltonracert-setop-precedence.patch` | SQLToNRACert (mirror `mandel/sqltonracert`) | `next` @ 6abd2d0 | merged as [mandel/sqltonracert#3](https://github.com/mandel/sqltonracert/pull/3) (2026-12-17, a258daf on `next`): `sql_parser.mly` parses `union`, `intersect` and `except` with SQL's precedence (`union` and `except` left-associative, `intersect` tighter) instead of all right-associative, which silently changed the result of a chain such as `q1 union q2 except q3`; no `.v` change (DECISIONS D51) |

The first three apply in that order: SQLFormalSemantics needs the ported
Q*cert, and SQLToNRACert needs both. The two smaller Q*cert patches are
independent of each other; dbcert's plain `make` needs the first of them
(DECISIONS D30). dbcert links the SQL front end from the last patch, which
applies on top of the SQLToNRACert port (D33), and binds parameters and
plans DML with the grammar of the last one (D47).
`qcert-js-bag-operations.patch` and `sqltonracert-setop-precedence.patch`
apply on the current `next` branches of their forks, independently of
each other; dbcert's test suites expect both (D50, D51).

## The statement guard

`check-statements.py` keeps these patches honest. It reads two source
trees, strips every proof body, and diffs what is left, which is the
statements: every `Lemma`, `Theorem`, `Definition`, `Fixpoint`,
`Inductive`, `Class`, `Record`, `Instance`, `Notation`, `Axiom` and
`Parameter`. A proof body is a `Proof.` … `Qed.` block, or an
*interactive* body, where tactics follow a declaration with no `Proof.`
and a closer ends them (`Definition Onat : Oset.Rcd nat.` … `Defined.` in
SQLFormalSemantics is written that way). Stripping is fenced so that it can
only ever drop text it recognises as a body: any declaration or other
vernacular command cancels a pending interactive body, so a statement next
to one is compared, not dropped.

Differences are sorted into buckets. Every bucket except the last is a
change a version port legitimately makes, each verified by normalising the
one thing it covers and re-comparing, and each printed in full with `-v`:

* **import-only** — a `Require` line, for a module the new standard
  library dropped, renamed or no longer pulls in transitively;
* **class-field attribute** — `:>` rewritten to `#[global] … ::`;
* **notation respacing** — whitespace around a notation token that Rocq 9
  only lexes when it stands apart from its operands;
* **Ltac body** — the body of an `Ltac` definition, which is tactic code;
* **plugin loading** — `Declare ML Module` and `Register` lines, which name
  a findlib package and bind names in the kernel's name table;
* **STATEMENT** — anything else. This must stay at zero.

Run it as `python3 -I upstream/check-statements.py OLD_TREE NEW_TREE [-v]`;
it exits non-zero if any statement changed.
`python3 -I upstream/test_check_statements.py` is its self-test: ten small
cases, including a statement change sitting between a finished definition
and a later `Qed.`, which a guard without the fence above strips silently
(checked by deleting the fence: that case then fails).

Current results:

| | Q*cert | SQLFormalSemantics | SQLToNRACert |
|---|---|---|---|
| files compared | 467 | 42 | 25 |
| import-only | 33 | 5 | 3 |
| class-field attribute | 14 | 0 | 0 |
| notation respacing | 3 | 0 | 0 |
| Ltac body | 0 | 2 | 0 |
| plugin loading | 0 | 0 | 1 |
| **STATEMENT** | **0** | **0** | **0** |

## qcert-rocq9-wip.patch — Q*cert from Coq 8.16 to Rocq 9.0

Part of the port described in DECISIONS.md D10. Against `master`, which
targets Coq 8.15–8.16, this patch takes the Coq development from 0 to
**all 459 modules** listed in `Makefile.coq_modules` compiling under
Rocq 9.0.0, and `make qcert-ocaml-extract` then runs, producing the 259
extracted OCaml modules. It touches 61 files with 68 insertions and 115
deletions, and changes no statement of any theorem, which
`check-statements.py` verifies mechanically.

Four kinds of change, all of them the documented migrations:

1. **Class fields `:>` become `::`** (36 occurrences in 14 files). In Coq
   8.17 the meaning of `:>` inside a `Class` record changed from
   "declare this field as an instance" to "declare it as a coercion", and
   `::` took over the old meaning. Left as `:>`, fields such as
   `meet_morphism :> Proper (eqA ==> eqA ==> eqA) meet` in
   `Utils/Lattice.v` stop being instances, so typeclass resolution can no
   longer find them and every setoid rewrite that needs them fails with
   undefined evars. Every one of the 36 occurrences was checked to be a
   field of a `Class`, not of a plain `Record`.

2. **Imports of stdlib modules Rocq 9 removed.** `Min`, `Max`, `NPeano`
   and `Zdigits` are gone. In this development they were dead imports in
   all but one place, so the imports are simply deleted. The exception is
   `Updates/UPropag.v`, where `Max.max_idempotent` becomes
   `Nat.max_idempotent`, the same lemma under its current name.

3. **Notation respacing.** Rocq 9 lexes `@ₐ` only when it stands apart
   from its operands, so `op@ₐd` becomes `op @ₐ d`, in three files. Two of
   those sites are inside lemma statements, where the change is whitespace
   and the parsed term is identical.

4. **Proof scripts, four so far.** Every one of them is a tactic that now
   closes more goals than it used to, leaving a bullet or a dispatch with
   nothing to work on. The redundant lines are removed. Every lemma keeps
   its statement and still closes with `Qed`.

   | File | Lemma | What changed |
   |---|---|---|
   | `Utils/StringAdd.v` | `substring_split` | two of three bullets dropped; `simpl; trivial` now closes those cases |
   | `Utils/StringAdd.v` | the lemma following it | one of two bullets dropped, same reason |
   | `NNRC/Lang/NNRCStratify.v` | `eval_nnrc_with_substs` helper, line 1286 | trailing `rewrite IHsdefs; trivial` dropped; `match_case`'s own `trivial` now closes the goal |
   | `Translation/Typing/TNRAtocNNRC.v` | line 113 | trailing `eapply Forall_nil` dropped; the preceding `econstructor; eauto` now closes it |
   | `Translation/Typing/TcNRAEnvtocNNRC.v` | line 112 | same, `eapply Forall_nil` dropped |
   | `cNRAEnv/Lang/cNRAEnv.v` | `cNRAEnvEither` case, line 1381 | the dispatch `[rewrite IHae1|rewrite IHae2]` expected two goals and faced five, because `simpl; trivial` now leaves a different split; replaced by `solve [rewrite IHae1; reflexivity | rewrite IHae2; reflexivity]`, which is insensitive to the count |
   | `NNRC/Optim/TNNRCRewrite.v` | `tnnrcproject_over_rec_nin`, line 1221 | `destruct …; [| intuition]; [intuition | ]` became a one-goal dispatch because `intuition` now closes both branches; reduced to `[intuition | ]`, keeping the `~ In s sl` branch the rest of the proof needs |
   | `Translation/Lang/NNRCtoNNRCMR.v` | two sites, lines 363 and 416 | `case (equiv_dec output output)` silently stopped matching, because the `if` in the goal is at type `var` while a fresh `equiv_dec` elaborates at `string`; replaced by an explicit `destruct (@equiv_dec var … output output)` followed by the `string`-typed one |
   | `Translation/Lang/ImpDatatoImpEJson.v` | two sites, lines 499 and 666 | `rewrite H0` stopped matching because the goal holds `map (imp_data_expr_eval h σ) el` while `case_eq` had produced the eta-expanded `map (fun x => imp_data_expr_eval h σ x) el`; the `case_eq` argument is eta-reduced so the two agree again |
   | `LambdaNRA/Typing/TLambdaNRA.v` | lines 176, 209 and 297 | three rewrites of `lnra_lambda_eval_lambda_eq` and one `omap_product_ext` are now no-ops, because that lemma holds by `reflexivity` and Rocq 9 already presents the reduced form; the dead rewrites are removed |
   | `Tests/LambdaNRATest.v` | `T1lr_equiv`, three sites | see below |

### `Tests/LambdaNRATest.v` — the last one, and why it took three changes

`T1lr_equiv` proves two lambda-NRA expressions equivalent. Everything that
broke in it comes from one fact: `olift f x` is *definitionally* the match
it abbreviates, and Rocq 9 presents goals in the reduced form where Coq
8.16 left `olift` folded. Three consequences, each needing its own fix.

1. **Line 112, `rewrite H`.** The hypothesis holds
   `olift (fun d1 => match d1 with drec r => edot r "addr" | _ => None end)
   (edot …)` while the goal holds the fused
   `match edot … with Some (drec r) => edot r "addr" | _ => None end`.
   `unfold olift in H` makes the two agree. That in turn makes the next
   line, `rewrite olift_some`, a no-op, so it is removed.

2. **The second `*` bullet, line 152.** Its `repeat match_destr` used to
   close the goal and now leaves three, the first of which is the two
   sides of an equation differing only in `d0` versus `d1`. Those are the
   same value: one side has already resolved
   `edot (rec_sort (env ++ [("a", d)])) "a"` to `d` and the other has
   not. The first `*` bullet, immediately above, already contains the
   lookup dance that resolves it, so the second bullet now does the same:
   `unfold edot; simpl; rewrite (@assoc_lookupr_drec_sort string ODT_string);
   rewrite @assoc_lookupr_app; simpl; trivial`.

3. **The second `-` bullet, line 160.** `match_case` here now leaves two
   goals where it left one, and the script's `.`-separated tactics only
   ever addressed the first. The two goals also differ: one still
   mentions `lambda_nra_eval` and the other does not, and one closes by
   `discriminate` on the rewritten hypothesis while the other closes by
   rewriting the hypothesis into the goal, which collapses it to
   `None = None`. The whole branch is now one chained tactic that covers
   both:
   `match_case; intros; try unfold lambda_nra_eval in H, H0;
   unfold olift in H, H0; rewrite H in H0; simpl in H0; try discriminate;
   rewrite H; simpl; trivial`.

The statement of `T1lr_equiv` is untouched and it closes with `Qed`.

### The OCaml side

Done. Q*cert `master` added a dependency on the `wasm` library (1.0.1)
that `v2.1.1` did not have; with it built (DECISIONS D19),
`dune build -p coq-qcert` completes with zero errors (D21).

### How to probe a goal count

`all: idtac "MARK"` is unreliable here, because it reports one mark when
there are no goals at all. Use `Show.` instead and read whether it prints
`No more goals.` or `N goals`:

```sh
head -<line before the failure> FILE.v > probe.v
printf '      Show.\n      Abort.\n' >> probe.v
coqc -R compiler/core Qcert probe.v
```

## sqlformalsemantics-rocq9.patch — SQLFormalSemantics from Coq 8.11 to Rocq 9.0

Against `with-floats` @ ed00030, the branch dbcert builds against. All 42
modules compile under Rocq 9.0.0 and install under `user-contrib/SQLFS`.
29 files, 977 insertions and 836 deletions, most of it one mechanical
change repeated: Rocq 9 removed the `Arith` compatibility names, so
arithmetic lemmas are called by their `Nat` names. Why this branch and not
`parser+8.15` is DECISIONS D22.

1. **Stdlib renames** (733 lines). `plus_0_r` → `Nat.add_0_r`,
   `le_lt_trans` → `Nat.le_lt_trans`, `le_O_n` → `le_0_n`, and so on; the
   qualified forms `Le.le_trans`, `Plus.plus_comm`, `Mult.mult_0_r` go the
   same way. Each target was checked to exist and to state the same thing.
   Two are not named alike: `le_plus_l : n <= n + m` is `Nat.le_add_r` and
   `le_plus_r : n <= m + n` is `Nat.le_add_l`.
2. **No drop-in successor, replaced by a checked term.** `lt_n_S` (by
   `le_n_S`, the same proof term at `n := S x`), `mult_lt_compat_r` (via
   `Nat.mul_lt_mono_pos_r` and the file's own `power4_ge_one`),
   `le_plus_trans` (by `fun H => Nat.le_trans _ _ _ H (Nat.le_add_r _ _)`),
   and one `omega` → `lia`.
3. **Twelve redundant rewrites dropped** in `data/sql/SqlAlgebra.v`:
   Rocq 9 already presents the goal unfolded, so the `*_unfold` rewrite
   finds nothing and fails. Each was confirmed to close without it.
4. **Imports.** `Max` is no longer a module; two files `Require Arith`
   directly where it used to arrive transitively; Q*cert's `Utils/Float`
   is now `Utils/FloatAdd`.
5. **Build.** `-w -fragile-hint-constr` in `_CoqProject`, because Rocq 9
   makes that deprecation an error; `src/Makefile` regenerated by
   coq_makefile 9.0.0 (tracked, and byte-identical to the tool's output).
6. **opam.** `coq-sqlformalsemantics.opam` depends on `rocq-core` and
   `rocq-stdlib` 9.0 and `rocq-jsast`, and pins Q*cert to the Rocq 9 port on
   `mandel/qcert` and JsAst to v4.0.0. Not exercised with opam (D1).

The two Ltac-body differences the guard reports are the same renames
inside `sql_size_tac`.

## sqltonracert-rocq9.patch — SQLToNRACert from Coq 8.11 to Rocq 9.0

Against `main` @ 7d64ca2. All 25 modules compile from a clean tree with
nothing installed (162 s), install under `user-contrib/SQLToNRACert`, and
the plugin installs as the findlib package `plugins_datacert.plugin`.
From a file outside the tree,
`From SQLToNRACert Require Import Plugins.` followed by
`Parse_sql "select a from t where b > 1;" q.` defines
`q : sql_query TNull relname`. 13 files, 407 insertions and 246
deletions, of which 477 lines are the regenerated Makefile.

**The OCaml plugin.** Of its 13 modules, two touch Coq's OCaml API
(ARCHITECTURE.md, DECISIONS D3), and each needed one small change:

* `common/utils_coq.ml`: `UnivGen.constr_of_monomorphic_global` now takes
  an environment (passed `Global.env ()`, still read lazily), `Coqlib` is
  `Rocqlib`, and `Declare.proof_entry` lost its type parameter.
* `sql_parser/g_sql_parser.mlg`: `DECLARE PLUGIN` must name the findlib
  package the plugin is loaded as, or `Parse_sql` is never registered.

**Loading it.** Since Coq 8.16 plugins load through findlib, which needs
a META file. `plugins/META.plugins_datacert` is what coq_makefile 9.0.0
generates for this plugin; it is committed and listed in `_CoqProject`, so
the plain `coq_makefile -f _CoqProject -o Makefile` works. In
`plugins/Plugins.v`, which is the one plugin-loading difference the
guard reports:

* `Declare ML Module "plugins_datacert"` becomes
  `"plugins_datacert.plugin"`, the findlib name;
* two `Register` lines are added. The plugin builds Coq strings by
  looking up `plugins.syntax.String` and `plugins.syntax.EmptyString`,
  which Coq 8.11's `String.v` registered and Rocq 9's does not (it
  registers `core.string.*`). The file already registers `Ascii` and
  `string` under that prefix itself, so the missing two follow the same
  pattern rather than the plugin switching names.

**Build order.** Rocq 9 computes all dependencies in one pass into
`.Makefile.d`, and `_CoqProject` lists the menhir and ocamllex outputs,
so `Makefile.local` gains one rule making those exist first.

**Installing the archive.** dbcert links the plugin's native archive
`plugins_datacert.a` along with its `.cmxa`. coq_makefile 9.0.0 installs
the `.cmxa` into the findlib directory but not the `.a`, and the old
`install-extra` rule copied the `.a` to `user-contrib/SQLToNRACert/plugins`,
where nothing looks for it any more. The rule now adds it to the findlib
package with `$(call findlib_install, plugins/plugins_datacert.a, -add)`,
next to the `.cmxa` that needs it.

**Theories.** The same renames as SQLFormalSemantics, plus
`Plus.le_plus_trans` (24 uses, all `apply`) replaced by the term above,
whose type `n <= m -> n <= m + p` was checked with `Check` in Rocq 9.0;
`AxiomFloat.v` imports `Utils/FloatAdd`, with its three axioms and the
`float_add_assoc_comm` record unchanged; two files `Require Arith`
directly. Two `Max.max_comm` / `Min.min_comm` mentions inside
commented-out tactics are deliberately left as they were.

**opam.** `coq-sqltonracert.opam` gets the same changes as
SQLFormalSemantics', and pins SQLFormalSemantics to the `mandel` mirror's
`with-floats`. Not exercised with opam (D1).

**Rebuilding with an older copy installed.** findlib resolves an installed
`plugins_datacert` before the local tree, so `Plugins.v` can be compiled
against the stale plugin before the new one is built. Remove the old copy
first.

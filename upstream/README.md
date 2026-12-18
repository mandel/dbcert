# Upstream contributions

dbcert builds on four other projects, and the work on it needed changes in
three of them. Those changes are not applied silently to a checkout. Each
one is on a branch of a fork or mirror that the dbcert maintainers
control, reviewed as a pull request there, and described below with its
rationale. Each branch can be proposed to its upstream as it is.

| Upstream | Base | Branch to propose | Fork pull requests |
|---|---|---|---|
| Q\*cert, [querycert/qcert](https://github.com/querycert/qcert) | `master` @ e112de6 | [mandel/qcert](https://github.com/mandel/qcert) `next` | [#1](https://github.com/mandel/qcert/pull/1) to [#7](https://github.com/mandel/qcert/pull/7) |
| SQLFormalSemantics (framagit; mirror [mandel/SQLFormalSemantics](https://github.com/mandel/SQLFormalSemantics)) | `with-floats` @ ed00030 | `next-with-floats` | three commits, then [#2](https://github.com/mandel/SQLFormalSemantics/pull/2) and [#4](https://github.com/mandel/SQLFormalSemantics/pull/4) |
| the same | `master` @ 8cf4740 | `next` | two commits, then [#3](https://github.com/mandel/SQLFormalSemantics/pull/3) and [#5](https://github.com/mandel/SQLFormalSemantics/pull/5) |
| SQLToNRACert ([framagit](https://framagit.org/formaldata/sqltonracert); mirror [mandel/sqltonracert](https://github.com/mandel/sqltonracert)) | `main` @ 7d64ca2 | `next` | five commits, then [#2](https://github.com/mandel/sqltonracert/pull/2) to [#5](https://github.com/mandel/sqltonracert/pull/5) |
| JsAst, [querycert/jsast](https://github.com/querycert/jsast) | `v4.0.0` | none: used as released | |
| dbcert, [dbcert/dbcert](https://github.com/dbcert/dbcert) | `main` @ 74641df | [mandel/dbcert](https://github.com/mandel/dbcert) `next` | [#3](https://github.com/mandel/dbcert/pull/3) to [#20](https://github.com/mandel/dbcert/pull/20); the description to propose it with is [`dbcert-pull-request.md`](dbcert-pull-request.md) |

dbcert builds against SQLFormalSemantics' `with-floats` line (DECISIONS
D22), so `next-with-floats` is the branch it needs; `next` is the same
port applied to `master`, so that branch does not fall behind.

Size of each branch over its base, generated files included:

| Branch | Files | Insertions | Deletions |
|---|---|---|---|
| Q\*cert `next` | 81 | 254 | 144 |
| SQLFormalSemantics `next-with-floats` | 31 | 1084 | 864 |
| SQLFormalSemantics `next` | 30 | 1080 | 861 |
| SQLToNRACert `next` | 22 | 634 | 282 |

`git diff BASE BRANCH` in a clone of the fork gives the patch to send to an
upstream that takes patches rather than pull requests.

## Order, and what changes on the way

The branches depend on each other in one direction: SQLFormalSemantics
needs the ported Q\*cert, SQLToNRACert needs both, and dbcert needs all
three. They are proposed in that order.

On the forks, each opam file pins its dependencies to the forks'
branches with `pin-depends`, because none of the ports is released.
For example, `coq-sqltonracert.opam` has:

```
pin-depends: [
  [ "coq-qcert.3.0.0" "git+https://github.com/mandel/qcert.git#next" ]
  [ "rocq-jsast.3.0.0" "git+https://github.com/querycert/jsast.git#v4.0.0" ]
  [ "coq-sqlformalsemantics.dev" "git+https://github.com/mandel/SQLFormalSemantics.git#next-with-floats" ]
]
```

As each dependency is merged upstream, the pins that name it move to the
upstream repository, and go once it is released on opam. dbcert's
`coq-dbcert.opam` pins all four, and its CI reads the private forks with
the `FORKS_TOKEN` secret (DECISIONS D53); neither is needed once the
dependencies are public.

## What was checked

* **No statement changed.** No definition, lemma, theorem, axiom or
  other statement was changed in any repository, only proof scripts,
  imports and build files. `check-statements.py`, below, checks every
  branch against its upstream base.
* **No proof was admitted.** `Admitted` and `admit.` were counted before
  and after each port: none was introduced (DECISIONS D-A0 to D-A6,
  D54).
* **No new axioms.** An added `Axiom` or `Parameter` is a statement,
  so the guard would report it. dbcert's README lists what `Print
  Assumptions` gives for its theorem.
* **Everything builds and passes, through opam.** On Rocq 9.3.1, with
  OCaml 4.14.2 and again with OCaml 5.5.2 (DECISIONS D59): Q\*cert's 461 Rocq files and its opam build steps,
  SQLFormalSemantics' 43 files on both branches, SQLToNRACert's 25 files
  and its plugin, all installed through opam from the branches above;
  then every step of dbcert's CI (DECISIONS D54). dbcert's CI does the
  same on every pull request, from a clean switch.

## The statement guard

`check-statements.py` keeps these branches honest. It reads two source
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

* **import-only**: `Require` lines (and blank lines), for a module the
  new standard library dropped, renamed or no longer pulls in
  transitively;
* **class-field attribute**: `:>` rewritten to `#[global] … ::`;
* **notation respacing**: whitespace around a notation token that Rocq 9
  only lexes when it stands apart from its operands;
* **Ltac body**: the body of an `Ltac` definition, which is tactic code;
  an added file that holds only `Ltac` definitions counts here too;
* **plugin loading**: `Declare ML Module` and `Register` lines, which name
  a findlib package and bind names in the kernel's name table;
* **hint declarations only**: `Hint` commands, which tell automation what
  to try and state nothing;
* **extraction directives only**: `Extract Constant` and `Extract
  Inductive`, which say what OCaml a constant becomes when extracted and
  state nothing in Rocq;
* **STATEMENT**: anything else. This must stay at zero.

The last two buckets, and the added-file case, are compared with
comments removed, so a change hidden in a comment is not one; a hint or
directive next to a changed statement still reports the statement.

Run it as `python3 -I upstream/check-statements.py OLD_TREE NEW_TREE [-v]`;
it exits non-zero if any statement changed.
`python3 -I upstream/test_check_statements.py` is its self-test: 19 small
cases, among them a statement change sitting between a finished definition
and a later `Qed.`, which a guard without the fence above strips silently
(checked by deleting the fence: that case then fails), and, for each new
bucket, a statement change it must not hide.

Each branch against its upstream base:

| | Q\*cert | SQLFS `next-with-floats` | SQLFS `next` | SQLToNRACert | dbcert `src/` |
|---|---|---|---|---|---|
| files compared | 469 | 43 | 43 | 25 | 2 |
| import-only | 34 | 6 | 5 | 3 | 0 |
| class-field attribute | 14 | 0 | 0 | 0 | 0 |
| notation respacing | 3 | 0 | 0 | 0 | 0 |
| Ltac body | 1 | 3 | 3 | 0 | 0 |
| plugin loading | 0 | 0 | 0 | 1 | 0 |
| hint declarations only | 0 | 1 | 1 | 0 | 0 |
| extraction directives only | 1 | 0 | 0 | 0 | 1 |
| **STATEMENT** | **0** | **0** | **0** | **0** | **1** |

The one Ltac body in Q\*cert, and one of the three in each
SQLFormalSemantics branch, is the added `IntuitionCompat.v` (Rocq 9.3,
below); the other two are the Rocq 9.0 renames inside `sql_size_tac`. The extraction
directive in Q\*cert is `wasm_ast_to_wasm` (mandel/qcert#5, below); the
one in dbcert is in `SQLJSExtraction.v`.

The one statement change is in dbcert, not in a dependency, and is
deliberate. dbcert was written against Q\*cert v2.1.1; `next` is
Q\*cert `master`, where the compiler's `query` type takes the ejson
model types (`enhanced_ejson`, `enhanced_foreign_ejson_runtime_op`)
instead of v2.1.1's instances (`enhanced_foreign_ejson`,
`enhanced_foreign_ejson_runtime`), which no longer typecheck there. The
notation `query_imp` in `theories/ToEJson.v` spells out those arguments,
so it changes with them. It still names the type of the enhanced
compiler's queries, and no lemma or theorem changed (DECISIONS D25,
approved in D29).

The base trees are the upstream commits in the first table; the dbcert
row compares `src/` of upstream `main` @ 74641df with `next`.

## Q\*cert

### Rocq 9.0 ([mandel/qcert#1](https://github.com/mandel/qcert/pull/1))

Part of the port described in DECISIONS.md D10. Against `master`, which
targets Coq 8.15–8.16, the port takes the Coq development from 0 to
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

4. **Proof scripts.** Every one of them is a tactic that now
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
   | `cNRAEnv/Lang/cNRAEnv.v` | `cNRAEnvEither` case, line 1381 | the dispatch `[rewrite IHae1\|rewrite IHae2]` expected two goals and faced five, because `simpl; trivial` now leaves a different split; replaced by `solve [rewrite IHae1; reflexivity \| rewrite IHae2; reflexivity]`, which is insensitive to the count |
   | `NNRC/Optim/TNNRCRewrite.v` | `tnnrcproject_over_rec_nin`, line 1221 | `destruct …; [\| intuition]; [intuition \| ]` became a one-goal dispatch because `intuition` now closes both branches; reduced to `[intuition \| ]`, keeping the `~ In s sl` branch the rest of the proof needs |
   | `Translation/Lang/NNRCtoNNRCMR.v` | two sites, lines 363 and 416 | `case (equiv_dec output output)` silently stopped matching, because the `if` in the goal is at type `var` while a fresh `equiv_dec` elaborates at `string`; replaced by an explicit `destruct (@equiv_dec var … output output)` followed by the `string`-typed one |
   | `Translation/Lang/ImpDatatoImpEJson.v` | two sites, lines 499 and 666 | `rewrite H0` stopped matching because the goal holds `map (imp_data_expr_eval h σ) el` while `case_eq` had produced the eta-expanded `map (fun x => imp_data_expr_eval h σ x) el`; the `case_eq` argument is eta-reduced so the two agree again |
   | `LambdaNRA/Typing/TLambdaNRA.v` | lines 176, 209 and 297 | three rewrites of `lnra_lambda_eval_lambda_eq` and one `omap_product_ext` are now no-ops, because that lemma holds by `reflexivity` and Rocq 9 already presents the reduced form; the dead rewrites are removed |
   | `Tests/LambdaNRATest.v` | `T1lr_equiv`, three sites | see below |

#### `Tests/LambdaNRATest.v` — the last one, and why it took three changes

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

#### The OCaml side

Done. Q*cert `master` added a dependency on the `wasm` library (1.0.1)
that `v2.1.1` did not have; with it built (DECISIONS D19),
`dune build -p coq-qcert` completes with zero errors (D21). Since
mandel/qcert#5, below, that backend is optional.

#### How to probe a goal count

`all: idtac "MARK"` is unreliable here, because it reports one mark when
there are no goals at all. Use `Show.` instead and read whether it prints
`No more goals.` or `N goals`:

```sh
head -<line before the failure> FILE.v > probe.v
printf '      Show.\n      Abort.\n' >> probe.v
coqc -R compiler/core Qcert probe.v
```

### The JavaScript runtime as a library ([mandel/qcert#2](https://github.com/mandel/qcert/pull/2))

Q\*cert v2.1.1 embedded its JavaScript runtime in `qcert_lib` (the
`Js_runtime` module); `master` no longer does, so a program that compiles
to JavaScript had to read the runtime's four `qcert-runtime-*.js` files
from a Q\*cert source tree. dbcert needs the runtime as a string, to ship
it with the code it generates. The pull request installs it as the
findlib library `coq-qcert.runtime.javascript`, generated from those same
files at build time, so an opam-installed Q\*cert is enough (DECISIONS
D25, D30).

### opam on Rocq 9 ([mandel/qcert#3](https://github.com/mandel/qcert/pull/3))

`coq-qcert.opam` depends on `rocq-core` and `rocq-stdlib` instead of
`coq`, and on `rocq-jsast`, JsAst's Rocq 9 package, pinned to its
`v4.0.0` tag.

### The bag operations of the JavaScript runtime ([mandel/qcert#4](https://github.com/mandel/qcert/pull/4))

Three bugs in `runtimes/javascript/runtime/qcert-runtime-core.js`, found
by dbcert's differential tests against SQLite (DECISIONS D50):

* `compare` is not a total order on objects with different fields, so
  `minus` and `min`, which implement SQL's `except` and `intersect` by
  sorting both sides, gave results that depended on the order of their
  input;
* `min` matched every left copy of a row with the same right copy, so
  `intersect all` kept too many;
* `natMin` and `natMax` returned the number `0`, not the BigInt `0n`,
  for an empty bag.

The runtime is not verified; the extracted compiler is unchanged.

### An optional WebAssembly backend, and `rocq makefile` ([mandel/qcert#5](https://github.com/mandel/qcert/pull/5))

Two problems stopped `coq-qcert` from installing from a git pin with
opam on Rocq 9 (DECISIONS D53):

1. **The WebAssembly runtime.** Dune builds it from
   `runtimes/assemblyscript/build/untouched.wasm`, which the
   AssemblyScript compiler generates through npm and git ignores. opam
   never runs npm, so every install stopped there, including for users
   who never target WebAssembly. The backend becomes the optional opam
   package `coq-qcert-wasm` (in `depopts`); without it a stub `Wasm_ast`
   is selected, whose functions fail with a message naming the package.
   One extraction directive changes so that the extracted compiler names
   the `wasm` library only through `Wasm_ast`: `wasm_ast_to_wasm` is
   extracted to `Wasm_ast.to_binary` instead of `Wasm.Encode.encode`.
   That is the extraction directive the guard reports.
2. **`coq_makefile` and `coqc`.** In Rocq 9 they come from the
   compatibility package `coq-core`, which `coq-qcert.opam` does not
   depend on. The build calls `rocq makefile` and `rocq compile`, which
   take the same arguments.

### Rocq 9.3 ([mandel/qcert#6](https://github.com/mandel/qcert/pull/6))

Proof scripts and one added file; DECISIONS D54 has the details.

* **`intuition` lost its `auto with *` fallback** (Rocq 9.2,
  rocq-prover/rocq#21129). Q\*cert calls `intuition` 2582 times, and
  about 380 of those calls relied on the fallback. Rather than rewrite
  each, the added `Utils/IntuitionCompat.v` sets the hook
  `Tauto.intuition_solver` back to Rocq 9.0's definition, and is
  required from the files every user of `intuition` depends on. If the
  hook is ever removed, the alternative is `intuition (auto with *)` at
  each call that needs it.
* **`dependent induction` generalizes less** (Rocq 9.3,
  rocq-prover/rocq#22001): two proof scripts use the induction
  hypotheses it now produces.
* `coq-qcert.opam` requires Rocq `>= 9.3.0 & < 9.4~`.

The optional WebAssembly backend cannot be installed with Rocq 9.3: its
`wasm` 1.0.1 library requires OCaml < 4.13, and Rocq 9.3 requires 4.14 or
later. Moving the backend to `wasm` 2.x is left for later; dbcert does
not use it.

### OCaml 5 ([mandel/qcert#7](https://github.com/mandel/qcert/pull/7))

`coq-qcert.opam` required OCaml `< 5.0`, a bound added with the Rocq 9
opam file as a precaution, without trying OCaml 5. With OCaml 5.5.2 and
Rocq 9.3.1, Q\*cert, SQLFormalSemantics and SQLToNRACert install through
opam with no other change, and dbcert's suites pass with the same
results as on 4.14.2, so the bound is removed (DECISIONS D59). The
optional `coq-qcert-wasm` keeps `< 4.13`.

## SQLFormalSemantics

### Rocq 9.0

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
   `mandel/qcert` and JsAst to v4.0.0. Exercised with opam since (D53).

The two Ltac-body differences the guard reports are the same renames
inside `sql_size_tac`.

On `next-with-floats` this is commit cfaf278, with the opam changes in
161aa05 and 93ff262; on `next`, bbe0016 and 34fcb1e.
[mandel/SQLFormalSemantics#1](https://github.com/mandel/SQLFormalSemantics/pull/1),
which proposed it against `with-floats` itself, was closed unmerged so
that the mirror's upstream branches stay as upstream has them.

### `rocq makefile` ([#2](https://github.com/mandel/SQLFormalSemantics/pull/2), [#3](https://github.com/mandel/SQLFormalSemantics/pull/3))

`src/Makefile` regenerates itself on every fresh clone, because git does
not keep `Makefile.conf`, and it did so with `coq_makefile`, which in
Rocq 9 comes from the compatibility package `coq-core`, not from
`rocq-core`. It calls `rocq makefile` instead; the generated Makefile is
the same except for the command it records for regenerating itself.

### Rocq 9.3 ([#4](https://github.com/mandel/SQLFormalSemantics/pull/4), [#5](https://github.com/mandel/SQLFormalSemantics/pull/5))

* `src/common/IntuitionCompat.v`, the same as Q\*cert's, for about a
  hundred calls to `intuition` that relied on its `auto with *` fallback.
* **Hints must be references** (Rocq 9.3, rocq-prover/rocq#21833):
  `Hint Resolve (Oeset.compare_eq_refl Elt)` in
  `common/sets/FiniteSetImpl.v` names the lemma,
  `Oeset.compare_eq_refl`, and unification finds the ordered set. That
  is the hint declaration the guard reports.
* **A second `Proof` is an error** (Rocq 9.3, rocq-prover/rocq#21865):
  two removed.
* The tracked `src/Makefile` is what Rocq 9.3's `rocq makefile`
  generates, and the opam file requires Rocq `>= 9.3.0 & < 9.4~`.

## SQLToNRACert

### Rocq 9.0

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
`next-with-floats`. Exercised with opam since (D53).

**Rebuilding with an older copy installed.** findlib resolves an installed
`plugins_datacert` before the local tree, so `Plugins.v` can be compiled
against the stale plugin before the new one is built. Remove the old copy
first.

On `next` this is commit 822f55e, with the archive install in 0dbbc01
and the opam changes in 4f58443 and 813165f.
[mandel/sqltonracert#1](https://github.com/mandel/sqltonracert/pull/1),
which proposed it against `main` itself, was closed unmerged so that the
mirror's `main` stays as upstream has it.

### The SQL front end as a plain OCaml library (fb6ff71)

dbcert parses SQL with SQLToNRACert's grammar, but outside Rocq. The
nine modules of the front end that need only the OCaml standard library
(`Basics`, `Utils`, `Sqlcontext`, `Coq_sql_algebra`, `Sql_ast`,
`Sql_parser`, `Sql_lexer`, `ToCoq`, `Sqlparser`) are also built as the
findlib package `plugins_datacert.frontend`, module `Sql_frontend`, in
bytecode and native code, beside the unchanged plugin. dbcert's command
line and its JavaScript build link that package, and no Rocq library
(DECISIONS D3, D33). No `.v` file changes.

### Parameters, UPDATE, DELETE and INSERT … SELECT ([#2](https://github.com/mandel/sqltonracert/pull/2))

dbcert's library takes parameters (`?` as a value, as a table in `FROM`,
and `table ?`) and runs `insert`, `update` and `delete`, unverified, on
its in-memory tables. `sql_parser.mly` reads all of them so that there is
one grammar, not a second hand-written parser in dbcert. The translation
to Rocq refuses each of them by name, so the `Parse_sql` command and the
verified path accept exactly what they accepted before. No `.v` file
changes (DECISIONS D47).

### The precedence of `union`, `intersect` and `except` ([#3](https://github.com/mandel/sqltonracert/pull/3))

The grammar made all three right-associative and of equal precedence,
which silently changed the result of a chain such as
`q1 union q2 except q3`, parsed as `q1 union (q2 except q3)`. They now
have SQL's precedence: `union` and `except` left-associative, and
`intersect` binding tighter. Found by dbcert's differential tests
against SQLite. No `.v` file changes (DECISIONS D51).

### `rocq makefile` ([#4](https://github.com/mandel/sqltonracert/pull/4))

The same change as SQLFormalSemantics' #2.

### Rocq 9.3 ([#5](https://github.com/mandel/sqltonracert/pull/5))

* **The plugin API:** `Evd.univ_entry ~poly` takes a `PolyFlags.t`; the
  plugin passes `PolyFlags.default`, the monomorphic flags that `false`
  meant.
* `intuition` reaches SQLToNRACert through the `IntuitionCompat` of the
  two libraries below it: no `.v` file changes.
* The tracked `src/Makefile` is what Rocq 9.3's `rocq makefile`
  generates, and the opam file requires Rocq `>= 9.3.0 & < 9.4~`.

## js_of_ocaml

dbcert's property tests found that js_of_ocaml 5.6's conversions between
JavaScript strings and OCaml strings were off by one at the surrogates:
U+10FC00 to U+10FFFF were lost going into OCaml, and U+D7FF coming out
(DECISIONS D49). This directory held a patch for it, never proposed,
because js_of_ocaml 6.1.0 had already fixed it upstream
(ocsigen/js_of_ocaml#2008, and its move to `TextEncoder` and
`TextDecoder`). With js_of_ocaml 6.5.0, which dbcert's CI uses, all
1 112 064 code points convert both ways. dbcert keeps its own conversion
in `src/extraction/dbcertJS.ml`, because it reports a string with a lone
surrogate as an error where js_of_ocaml replaces the surrogate with
U+FFFD.

## The patch files this directory used to hold

Before the forks had branches, each change was kept here as a patch
file. All of them are now merged into the branches above, so they were
removed; they are in this repository's history. `qcert-rocq9-wip.patch`
is mandel/qcert#1, `qcert-js-runtime-lib.patch` #2, `qcert-opam-rocq9.patch`
#3 and `qcert-js-bag-operations.patch` #4; `sqlformalsemantics-rocq9.patch`
is cfaf278 on `next-with-floats`; `sqltonracert-rocq9.patch` is 822f55e,
`sqltonracert-frontend-lib.patch` fb6ff71, `sqltonracert-parameters-dml.patch`
mandel/sqltonracert#2 and `sqltonracert-setop-precedence.patch` #3.
`js_of_ocaml-utf8-surrogates.patch` was not needed, as above.

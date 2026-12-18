#!/usr/bin/env python3
"""Self-test for check-statements.py.

Each case writes an old and a new copy of one small .v file (or only the
new one, for an added file) and checks which bucket the guard sorts the
difference into.  The cases that matter
most are the ones where a statement changes next to a proof body: the
guard must report those as STATEMENT, never strip them away.

Usage:  python3 -I upstream/test_check_statements.py
"""

import os, subprocess, sys, tempfile

GUARD = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'check-statements.py')

CASES = [
    # (name, old, new, expected bucket)
    ("Proof. body: tactic change is not a statement",
     "Lemma l : 1 = 1.\nProof.\n  reflexivity.\nQed.\n",
     "Lemma l : 1 = 1.\nProof.\n  trivial.\nQed.\n",
     None),
    ("interactive Definition: tactic change is not a statement",
     "Definition d : nat.\n  exact 0.\nDefined.\n",
     "Definition d : nat.\n  apply O.\nDefined.\n",
     None),
    ("interactive Definition: changed type is a statement",
     "Definition d : nat.\n  exact 0.\nDefined.\n",
     "Definition d : bool.\n  exact 0.\nDefined.\n",
     "STATEMENT"),
    ("multi-line statement before an interactive body",
     "Definition d :\n  nat.\n  exact 0.\nDefined.\n",
     "Definition d :\n  bool.\n  exact 0.\nDefined.\n",
     "STATEMENT"),
    ("unlisted command between a definition and a closer is compared",
     "Definition x := 3.\nAdd Parametric Morphism : f with signature eq ==> eq as f_m.\n"
     "  auto.\nQed.\n",
     "Definition x := 3.\nAdd Parametric Morphism : f with signature eq ==> iff as f_m.\n"
     "  auto.\nQed.\n",
     "STATEMENT"),
    ("attribute-prefixed Instance with an interactive body",
     "#[global] Instance i : C nat.\n  constructor.\nDefined.\n",
     "#[global] Instance i : C bool.\n  constructor.\nDefined.\n",
     "STATEMENT"),
    ("Ltac body change has its own bucket",
     "Ltac t := auto.\nLemma l : True.\nProof. t. Qed.\n",
     "Ltac t := trivial.\nLemma l : True.\nProof. t. Qed.\n",
     "Ltac"),
    ("Declare ML Module has its own bucket",
     'Declare ML Module "p".\n',
     'Declare ML Module "p.plugin".\n',
     "plugin loading"),
    ("Require change is import-only",
     "Require Import List.\nLemma l : True.\nProof. auto. Qed.\n",
     "Require Import List Arith.\nLemma l : True.\nProof. auto. Qed.\n",
     "import-only"),
    ("Require and a blank line are import-only",
     "Lemma l : True.\nProof. auto. Qed.\n",
     "Require Import M.\n\nLemma l : True.\nProof. auto. Qed.\n",
     "import-only"),
    ("a hint by term becomes a hint by reference: its own bucket",
     "Local Hint Resolve (f_eq A)\n  (g_eq A) : db.\nLemma l : True.\nProof. auto. Qed.\n",
     "Require Import Lia.\nLocal Hint Resolve f_eq\n  g_eq : db.\nLemma l : True.\nProof. auto. Qed.\n",
     "hints"),
    ("a hint change does not hide a statement change",
     "Hint Resolve f : db.\nLemma l : 1 = 1.\nProof. auto. Qed.\n",
     "Hint Resolve g : db.\nLemma l : 2 = 2.\nProof. auto. Qed.\n",
     "STATEMENT"),
    ("an Extract directive has its own bucket",
     'Extract Constant c => "A.f".\nDefinition d := c.\n',
     'Extract Constant c => "B.g".\nDefinition d := c.\n',
     "extraction"),
    ("a new Extract directive with a comment and an import: extraction",
     'Require Import A.\nDefinition d := c.\n',
     'Require Import B.\n(* Why: c is realized\n   in OCaml. *)\nExtract Constant c =>\n  "fun x -> x".\nDefinition d := c.\n',
     "extraction"),
    ("a comment does not hide a statement change next to an Extract",
     'Extract Constant c => "A.f".\nDefinition d := c.\n',
     'Extract Constant c => "B.g".\n(* c *)\nDefinition d := (* c *) 0.\n',
     "STATEMENT"),
    ("an Extract change does not hide a statement change",
     'Extract Constant c => "A.f".\nDefinition d := c.\n',
     'Extract Constant c => "B.g".\nDefinition d := 0.\n',
     "STATEMENT"),
    ("an added file with only an Ltac redefinition is tactic code",
     None,
     "(* A header (* nested *) and a \"*)\" in a comment's string. *)\n"
     "Require Import Tauto.\n(** Doc. *)\nLtac Tauto.intuition_solver ::=\n  first [ solve [auto] | idtac ].\n",
     "Ltac"),
    ("an added file with a lemma is a statement",
     None,
     "Ltac t := auto.\nLemma l : True.\nProof. t. Qed.\n",
     "STATEMENT"),
    ("changed lemma statement",
     "Lemma l : 1 = 1.\nProof.\n  reflexivity.\nQed.\n",
     "Lemma l : 2 = 2.\nProof.\n  reflexivity.\nQed.\n",
     "STATEMENT"),
]

LABELS = {
    "STATEMENT": "STATEMENT differences:",
    "Ltac": "Ltac (tactic) bodies only:",
    "plugin loading": "plugin loading declarations only:",
    "import-only": "import-only differences:",
    "hints": "hint declarations only:",
    "extraction": "extraction directives only:",
}

def counts(out):
    got = {}
    for key, label in LABELS.items():
        for line in out.splitlines():
            if line.startswith(label):
                got[key] = int(line.split(':')[1])
    return got

failures = 0
for name, old, new, expected in CASES:
    with tempfile.TemporaryDirectory() as d:
        for side, text in (('old', old), ('new', new)):
            os.makedirs(os.path.join(d, side))
            if text is None:      # the file is added
                continue
            with open(os.path.join(d, side, 'F.v'), 'w') as f:
                f.write(text)
        r = subprocess.run([sys.executable, '-I', GUARD,
                            os.path.join(d, 'old'), os.path.join(d, 'new')],
                           capture_output=True, text=True)
        got = counts(r.stdout)
        nonzero = [k for k, v in got.items() if v]
        want = [expected] if expected else []
        ok = nonzero == want and (r.returncode != 0) == (expected == "STATEMENT")
        print("%s  %s" % ("ok  " if ok else "FAIL", name))
        if not ok:
            failures += 1
            print("      expected %s, got %s, exit %d" % (want, got, r.returncode))
print("%d of %d cases pass" % (len(CASES) - failures, len(CASES)))
sys.exit(1 if failures else 0)

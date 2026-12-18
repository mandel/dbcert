#!/usr/bin/env python3
"""Check that a port changed only proof scripts.

Reads two trees of Coq/Rocq sources, strips every proof body (the text
between Proof. and the Qed./Defined./Admitted./Abort. that closes it) and
diffs what is left.  What is left is the statements: Lemma, Theorem,
Definition, Fixpoint, Inductive, Class, Record, Instance, Notation,
Axiom, Parameter, the Require lines and the comments.

A clean run means no statement changed and the port only rewrote tactics.
Import lines are reported separately, because a version port legitimately
drops imports of modules the new standard library no longer has, and that
is not a statement change; so are hint declarations, extraction
directives, Ltac bodies, plugin loading and two syntactic migrations.

Usage:  check-statements.py OLD_TREE NEW_TREE [-v]
"""

import sys, os, re, difflib

CLOSERS = re.compile(r'^\s*(Qed|Defined|Admitted|Abort|Save)\s*\.', re.M)
OPENER = re.compile(r'^\s*(Proof|Next Obligation|Obligation\s+\d+)\s*[.;]', re.M)
REQUIRE = re.compile(r'^\s*(From\s+\S+\s+)?Require\b')
# The Coq 8.17 migration of class fields: ":>" used to declare a field as an
# instance and now declares a coercion, while "::" took over the old meaning.
# Rewriting one to the other preserves the declaration exactly; leaving it
# alone is what would change it.  Normalise both to tell them apart from a
# real edit to a field's name or type.
FIELD_ATTR = re.compile(r'\s*::\s*|\s*:>\s*')
# Rocq 9 makes a "::" field instance export-local, where the old ":>" was
# global, so the faithful migration writes "#[global] f :: T".  Strip that
# attribute only on lines that carry a field separator, so it cannot mask a
# locality change anywhere else.
FIELD_GLOBAL = re.compile(r'#\[global\]\s*')

def norm_field(line):
    if '::' in line or ':>' in line:
        line = FIELD_GLOBAL.sub('', line)
    return FIELD_ATTR.sub(' @ ', line)
# Notation tokens whose surrounding whitespace the port had to change,
# because Rocq 9 only lexes them when they stand apart from their operands.
# Coq is insensitive to that spacing once the term parses, so normalising it
# separates a respacing from a real edit.  Extend this list, never widen it
# to "any whitespace".
RESPACED_TOKENS = ['@ₐ', '@ₑ']
NOTATION_SPACE = re.compile('|'.join(r'\s*' + re.escape(t) + r'\s*'
                                     for t in RESPACED_TOKENS))

# Declarations whose statement may be followed by an interactive body.  An
# optional attribute list and locality/program prefixes are allowed.
PREFIX = r'(?:#\[[^\]]*\]\s*)*(?:(?:Local|Global|Polymorphic|Monomorphic|Program)\s+)*'
HEADER = re.compile(r'^\s*' + PREFIX + r'(Lemma|Theorem|Definition|Fixpoint|CoFixpoint|'
                    r'Instance|Corollary|Remark|Example|Proposition|Fact|Let)\b')
# Any other line that opens with a capital or an attribute is a vernacular
# command (Inductive, Hint, Arguments, an unlisted declaration form...).
# Tactics are lower case.  Such a line cancels a pending interactive body,
# so text the stripper does not recognise is always compared, never dropped.
VERNAC = re.compile(r'^\s*(#\[|[A-Z])')
LTAC = re.compile(r'^\s*(Local\s+|Global\s+)?Ltac\b')

ENDS_STMT = re.compile(r'\.\s*$')

def strip_proofs(text, strip_ltac=False):
    """Drop proof bodies, keep statements.

    Three shapes of body are recognised.  A `Proof.`-opened block, closed by
    Qed/Defined/Abort/Admitted.  An *interactive* declaration, where tactics
    follow the statement with no `Proof.` at all and a closer ends it -- this
    is how `Definition Onat : Oset.Rcd nat.` is written in
    SQLFormalSemantics.  Before this was recognised those tactics were
    compared as if they were statements, which is safe but reports false
    positives.  And, when `strip_ltac` is set, the body of an `Ltac`
    definition, which is tactic code rather than a statement.

    Stripping an interactive body is the risky direction, so it is fenced:
    the body is dropped only when its closer is seen, only back to the end
    of a recognised declaration, and the candidate start is cancelled by
    any new declaration or other vernacular command.  Whatever the stripper
    does not recognise is therefore compared, never dropped.
    """
    out = []
    mode = None       # None, 'proof' or 'ltac'
    in_stmt = False   # inside the text of a declaration
    body_at = None    # index in `out` where an interactive body may start
    for line in text.splitlines():
        if mode == 'proof':
            if CLOSERS.match(line):
                mode = None
            continue
        if mode == 'ltac':
            if ENDS_STMT.search(line):
                mode = None
            continue
        if strip_ltac and LTAC.match(line):
            out.append("<ltac>")
            in_stmt, body_at = False, None
            if not ENDS_STMT.search(line):
                mode = 'ltac'
            continue
        if OPENER.match(line):
            out.append("<proof>")
            in_stmt, body_at = False, None
            mode = 'proof'
            continue
        if body_at is not None and CLOSERS.match(line):
            del out[body_at:]
            out.append("<proof>")
            body_at = None
            continue
        out.append(line)
        if in_stmt:
            if ENDS_STMT.search(line):
                in_stmt, body_at = False, len(out)
        elif HEADER.match(line):
            if ENDS_STMT.search(line):
                body_at = len(out)
            else:
                in_stmt, body_at = True, None
        elif VERNAC.match(line):
            body_at = None
    return out

PLUGIN_DECL = re.compile(r'^\s*(Declare\s+ML\s+Module|Register)\b')

# A hint only steers proof search (auto, eauto, typeclass resolution), and an
# Extract directive only chooses the OCaml that extraction writes for a
# constant, which is trusted, not proved.  Neither is a statement.  Rocq 9.3
# forbids hints that are terms rather than references, and a backend made
# optional changes where a constant is realized, so both get their own
# bucket -- printed, never hidden, and only for whole commands that start
# with these words.
HINT = re.compile(r'^\s*(?:#\[[^\]]*\]\s*)*(?:(?:Local|Global|Export)\s+)?Hint\b')
EXTRACT = re.compile(r'^\s*Extract\s+(?:Inlined\s+)?(?:Constant|Inductive)\b')

def drop_commands(lines, start):
    """Drop each command whose first line matches `start`, through the
    line that ends it, and the Require lines and blank lines."""
    out, skipping = [], False
    for l in lines:
        if skipping:
            if ENDS_STMT.search(l):
                skipping = False
            continue
        if start.match(l):
            skipping = not ENDS_STMT.search(l)
            continue
        if l.strip() and not REQUIRE.match(l):
            out.append(l)
    return out

def strip_comments(text):
    """Coq comments, nested, outside strings."""
    out, depth, i, in_str = [], 0, 0, False
    while i < len(text):
        two = text[i:i + 2]
        if in_str:
            if depth == 0:
                out.append(text[i])
            if text[i] == '"':
                in_str = False
            i += 1
        elif two == '(*':
            depth, i = depth + 1, i + 2
        elif two == '*)' and depth > 0:
            depth, i = depth - 1, i + 2
        else:
            if text[i] == '"':
                in_str = True
            if depth == 0:
                out.append(text[i])
            i += 1
    return ''.join(out)

def only_ltac(path):
    """An added file that holds Ltac definitions only, with comments and
    Require lines: tactic code, not statements."""
    with open(path, encoding='utf-8', errors='replace') as f:
        lines = strip_proofs(strip_comments(f.read()), strip_ltac=True)
    rest = [l for l in lines if l.strip() and l != '<ltac>' and not REQUIRE.match(l)]
    return not rest and '<ltac>' in lines

def drop_plugin(lines):
    return [l for l in lines if not PLUGIN_DECL.match(l)]

def difflines(a, b):
    return [l for l in difflib.unified_diff(a, b, lineterm='', n=0)
            if l.startswith(('+', '-')) and not l.startswith(('+++', '---'))]

def statements(path, strip_ltac=False, comments=True):
    with open(path, encoding='utf-8', errors='replace') as f:
        text = f.read()
    return strip_proofs(text if comments else strip_comments(text), strip_ltac)

def walk(root):
    for base, _, files in os.walk(root):
        for name in sorted(files):
            if name.endswith('.v'):
                full = os.path.join(base, name)
                yield os.path.relpath(full, root), full

def main():
    args = [a for a in sys.argv[1:] if not a.startswith('-')]
    verbose = '-v' in sys.argv
    if len(args) != 2:
        print(__doc__)
        return 2
    old_root, new_root = args
    old = dict(walk(old_root))
    new = dict(walk(new_root))

    changed_statements = []   # real findings
    changed_imports = []      # allowed by a version port
    changed_attrs = []        # the ":>" to "::" class-field migration
    changed_space = []        # notation respacing forced by the new lexer
    changed_ltac = []         # only the body of an Ltac definition differs
    changed_plugin = []       # only plugin loading / name registration differs
    changed_hints = []        # only hint declarations differ (and imports)
    changed_extract = []      # only extraction directives differ (and imports)
    for rel in sorted(set(old) | set(new)):
        if rel not in old:
            if only_ltac(new[rel]):
                changed_ltac.append((rel, ["file added, with Ltac definitions only"]))
            else:
                changed_statements.append((rel, ["file added"]))
            continue
        if rel not in new:
            changed_statements.append((rel, ["file removed"]))
            continue
        a, b = statements(old[rel]), statements(new[rel])
        if a == b:
            continue
        # An Ltac body is tactic code, not a statement.  Report it as its own
        # category rather than hiding it or calling it a statement change.
        # "Declare ML Module" names a findlib package and "Register" binds a
        # name in the kernel's name table.  Neither is a mathematical
        # statement, and a plugin ported to a new Rocq cannot load without
        # them, so they get their own bucket -- printed, never hidden.
        if drop_plugin(a) == drop_plugin(b):
            changed_plugin.append((rel, difflines(a, b)))
            continue
        if statements(old[rel], True) == statements(new[rel], True):
            changed_ltac.append((rel, difflines(a, b)))
            continue
        diff = [l for l in difflib.unified_diff(a, b, lineterm='', n=0)
                if l.startswith(('+', '-')) and not l.startswith(('+++', '---'))]
        body = [l for l in diff if l[1:].strip() and not REQUIRE.match(l[1:])]
        if not body:
            changed_imports.append((rel, diff))
            continue
        # Hints and extraction directives are compared without comments,
        # which say nothing to Rocq, so that the comment explaining a new
        # directive does not hide what the directive is.
        ca, cb = statements(old[rel], comments=False), statements(new[rel], comments=False)
        if drop_commands(ca, HINT) == drop_commands(cb, HINT):
            changed_hints.append((rel, diff))
            continue
        if drop_commands(ca, EXTRACT) == drop_commands(cb, EXTRACT):
            changed_extract.append((rel, diff))
            continue
        # If normalising the field attribute makes the two sides equal, the
        # only thing that changed is instance-vs-coercion, not the field.
        na = [norm_field(l) for l in a]
        nb = [norm_field(l) for l in b]
        if na == nb:
            changed_attrs.append((rel, diff))
            continue
        # Rocq 9 lexes some notations only when they are surrounded by
        # spaces, so "op@ax" has to become "op @a x".  Coq is insensitive to
        # that whitespace once it parses, so collapsing runs of spaces tells
        # a respacing apart from a real edit.
        wa = [NOTATION_SPACE.sub('@', l) for l in na]
        wb = [NOTATION_SPACE.sub('@', l) for l in nb]
        if wa == wb:
            changed_space.append((rel, diff))
        else:
            changed_statements.append((rel, diff))

    print("files compared:                    %d" % len(set(old) | set(new)))
    print("import-only differences:           %d" % len(changed_imports))
    print("class-field attribute migrations:  %d" % len(changed_attrs))
    print("notation respacing only:           %d" % len(changed_space))
    print("Ltac (tactic) bodies only:         %d" % len(changed_ltac))
    print("plugin loading declarations only:  %d" % len(changed_plugin))
    print("hint declarations only:            %d" % len(changed_hints))
    print("extraction directives only:        %d" % len(changed_extract))
    print("STATEMENT differences:             %d" % len(changed_statements))
    if verbose:
        for rel, diff in changed_attrs:
            print("\n-- field attribute %s" % rel)
            for l in diff:
                print("   " + l)
        for rel, diff in changed_plugin:
            print("\n-- plugin loading %s" % rel)
            for l in diff:
                print("   " + l)
        for rel, diff in changed_hints:
            print("\n-- hints %s" % rel)
            for l in diff:
                print("   " + l)
        for rel, diff in changed_extract:
            print("\n-- extraction %s" % rel)
            for l in diff:
                print("   " + l)
        for rel, diff in changed_ltac:
            print("\n-- Ltac body %s" % rel)
            for l in diff:
                print("   " + l)
        for rel, diff in changed_space:
            print("\n-- respacing %s" % rel)
            for l in diff:
                print("   " + l)
        for rel, diff in changed_imports:
            print("\n-- imports %s" % rel)
            for l in diff:
                print("   " + l)
    for rel, diff in changed_statements:
        print("\nSTATEMENT CHANGED in %s" % rel)
        for l in diff[:40]:
            print("   " + l)
    return 1 if changed_statements else 0

if __name__ == '__main__':
    sys.exit(main())

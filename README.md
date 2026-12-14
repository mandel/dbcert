# DBCert

A runtime and a runner for [the Coq certified compiler from SQL to JavaScript](https://framagit.org/formaldata/sqltonracert).


## Requirements

This version builds with Rocq 9.0.0 and its standard library, OCaml
4.14.1, JsAst 4.0.0 and Node.js 22, against the Rocq 9 ports of its three
dependencies. Until those ports are accepted upstream, they come from these
forks, which `coq-dbcert.opam` pins:

| Dependency | Repository | Branch |
|---|---|---|
| Q*cert | https://github.com/mandel/qcert | `qcert-master-e112de6d` |
| SQLFormalSemantics | https://github.com/mandel/SQLFormalSemantics | `with-floats` |
| SQLToNRACert | https://github.com/mandel/sqltonracert | `main` |

The version for Coq 8.11.2 and Q*cert v2.1.1 is commit `74641df`.

### Install Node.js

https://nodejs.org/en/download/

### Install Opam

Q*cert depends on `wasm` 1.0.1, whose opam package requires OCaml < 4.13,
so create the switch with OCaml 4.12:

```
sudo curl -sL https://raw.githubusercontent.com/ocaml/opam/master/shell/install.sh > install.sh
echo | sudo sh install.sh
eval $(opam env)
opam switch create 4.12.1 || true
opam switch set 4.12.1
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

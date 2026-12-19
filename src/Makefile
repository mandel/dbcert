# Configuration variables
include Makefile.conf

# Build dbcert
all: extr

extr: .depend.extr
	$(MAKE) -C . cli

.depend.extr: proofextr
	$(OCAMLDEP) $(MLFILES) > .depend.extr
	$(OCAMLDEP) $(MLIFILES) >> .depend.extr

proofextr: Makefile.coq
	$(MAKE) -f Makefile.coq -C .

# include .depend.extr

## CLI

PROGRAM=dbcert

MLIFILES=extraction/sql_query_to_js.mli extraction/dbcert_lib.mli
MLFILES=extraction/sql_query_to_js.ml extraction/sql_compiler.ml extraction/sql_check.ml extraction/sql_explain.ml extraction/sql_prepare.ml extraction/js_runtime.ml extraction/dbcert_lib.ml extraction/dbcert.ml

CMI=$(MLIFILES:%.mli=%.cmi)
CMX=$(MLFILES:%.ml=%.cmx)
CMO=$(MLFILES:%.ml=%.cmo)
# Q*cert and the SQL front end are findlib packages.  The front end is
# plugins_datacert.frontend, the Rocq-free part of the SQLToNRACert plugin,
# so no Rocq library is linked and the same objects build in bytecode for
# js_of_ocaml.
PACKAGES=calendar,uri,str,coq-qcert$(JS_RUNTIME_PKG),plugins_datacert.frontend
OTHERLIB=-linkpkg -package $(PACKAGES)
QCERTLIB=-open Qcert_lib
DCERTLIB=-open Sql_frontend -I ./extraction

FLAGS=-rectypes

OCAMLC=ocamlfind ocamlc
OCAMLOPT=ocamlfind ocamlopt
OCAMLDEP=ocamlfind ocamldep -I extraction

cli: $(PROGRAM)

## The Q*cert JavaScript runtime, embedded for -link

# Q*cert v2.1.1 shipped its JavaScript runtime inside qcert_lib as the
# module Js_runtime.  Q*cert master installs it instead as the findlib
# library coq-qcert.runtime.javascript (module Javascript_runtime), built
# with v2.1.1's own recipe, and extraction/js_runtime.ml just names it.
#
# Fallback, for a Q*cert that predates that library: set QCERT to its
# source tree, and the runtime is generated from it with the same recipe.
# Either way the file is only replaced when its contents change, so that
# switching between the two cannot leave a stale one behind.
ifeq ($(QCERT),)
JS_RUNTIME_PKG=,coq-qcert.runtime.javascript

extraction/js_runtime.ml: FORCE
	echo 'let runtime = Javascript_runtime.runtime' > $@.tmp
	cmp -s $@.tmp $@ && rm -f $@.tmp || mv $@.tmp $@
else
QCERT_JS_RUNTIME=$(QCERT)/runtimes/javascript/runtime
JS_RUNTIME_FILES=$(addprefix $(QCERT_JS_RUNTIME)/qcert-runtime-,core.js tostring.js sql-date.js uri.js)

extraction/js_runtime.ml: $(JS_RUNTIME_FILES) FORCE
	(echo "let runtime = {runtime|"; cat $(JS_RUNTIME_FILES); echo '|runtime}') > $@.tmp
	cmp -s $@.tmp $@ && rm -f $@.tmp || mv $@.tmp $@
endif

FORCE:
.PHONY: FORCE

.SUFFIXES:.ml .mli .cmo .cmi .cmx

.mli.cmi:
	$(OCAMLC) -c $(FLAGS) $(OTHERLIB) $(QCERTLIB) $(DCERTLIB) $<

.ml.cmx:
	$(OCAMLOPT) -c $(FLAGS) $(OTHERLIB) $(QCERTLIB) $(DCERTLIB) $<

.ml.cmo:
	$(OCAMLC) -c $(FLAGS) $(OTHERLIB) $(QCERTLIB) $(DCERTLIB) $<

LINK=$(OCAMLOPT) $(FLAGS) $(OTHERLIB) $(QCERTLIB) $(DCERTLIB)

$(PROGRAM): $(CMI) $(CMO) $(CMX)
	$(LINK) -o $@ $(CMX)

## Unit tests for the library

# Everything but the command line interface itself.
LIBCMX=$(filter-out extraction/dbcert.cmx,$(CMX))
TESTPROGRAM=test_compile_sql

$(TESTPROGRAM): $(CMI) $(CMO) $(LIBCMX) tests/$(TESTPROGRAM).ml
	$(OCAMLOPT) -c $(FLAGS) $(OTHERLIB) $(QCERTLIB) $(DCERTLIB) tests/$(TESTPROGRAM).ml
	$(LINK) -o $@ $(LIBCMX) tests/$(TESTPROGRAM).cmx

# Compile every test query through the library and compare with the
# golden files, then replay the same corpus through the command line
# interface and the Node runner.
test: test-runtime $(PROGRAM) $(TESTPROGRAM)
	./$(TESTPROGRAM)
	./tests/run-golden.sh

# The JavaScript runtime on its own: needs Node.js only, not the compiler.
test-runtime:
	node tests/test_queryExec.js

## The compiler as a JavaScript module, built with js_of_ocaml

# dbcert.js exports compileSQL and the Q*cert runtime (see
# extraction/dbcertJS.ml).  The library objects are the native build's,
# compiled to bytecode, and js_of_ocaml turns the bytecode into JavaScript.
# bigstringaf, which Uri pulls in, ships its own JavaScript primitives.
JSOO=js_of_ocaml
JSOOFLAGS=--opt 3
JSOO_PRIMITIVES=$(shell ocamlfind query bigstringaf)/runtime.js
LIBCMO=$(filter-out extraction/dbcert.cmo,$(CMO))
BYTELINK=$(OCAMLC) $(FLAGS) $(OTHERLIB) $(QCERTLIB) $(DCERTLIB)

js: dbcert.js

dbcert.js: $(CMI) $(LIBCMO) extraction/dbcertJS.ml
	$(OCAMLC) -c $(FLAGS) $(OTHERLIB),js_of_ocaml $(QCERTLIB) $(DCERTLIB) extraction/dbcertJS.ml
	$(BYTELINK) -package js_of_ocaml -o dbcert.byte $(LIBCMO) extraction/dbcertJS.cmo
	$(JSOO) $(JSOOFLAGS) $(JSOO_PRIMITIVES) -o $@ dbcert.byte

# The unit tests of test_compile_sql, compiled to JavaScript and run under
# Node.js: the JavaScript build is held to the same golden files, byte for
# byte, as the native one.
test_compile_sql.js: $(CMI) $(LIBCMO) tests/$(TESTPROGRAM).ml
	$(OCAMLC) -c $(FLAGS) $(OTHERLIB) $(QCERTLIB) $(DCERTLIB) -o tests/$(TESTPROGRAM).cmo tests/$(TESTPROGRAM).ml
	$(BYTELINK) -o test_compile_sql.byte $(LIBCMO) tests/$(TESTPROGRAM).cmo
	$(JSOO) $(JSOOFLAGS) $(JSOO_PRIMITIVES) -o $@ test_compile_sql.byte

test-js: test_compile_sql.js dbcert.js lib/index.mjs
	node test_compile_sql.js
	node tests/test_dbcert_js.js
	node tests/test_data_model.js
	node tests/test_lib.mjs
	node tests/test_corpus.mjs

# Property tests of the library's marshalling (DECISIONS D49), and of the
# runtime's bag operations and aggregates against their Coq definitions
# (D50).  They need fast-check: npm ci --prefix tests, once.  RUNS sets
# the number of cases per property (100 by default).
RUNS=100
test-properties: dbcert.js lib/index.mjs
	node tests/test_properties.mjs $(RUNS)
	node tests/test_runtime.mjs $(RUNS)

# Differential tests against SQLite and alasql (D52): hand-written
# queries, and QUERIES generated ones from SEED.  They need
# better-sqlite3 and alasql: npm ci --prefix tests, once.
QUERIES=300
SEED=20261217
test-differential: dbcert.js lib/index.mjs
	node tests/test_differential.mjs $(QUERIES) $(SEED)

# The same tests, and the golden results, with every query compiled
# through Q*cert's optimisers (-optim), which the soundness theorem does
# not cover: the results must not change.
test-optim: $(PROGRAM) dbcert.js lib/index.mjs
	./tests/run-golden.sh -optim
	DBCERT_OPTIM=1 node tests/test_properties.mjs $(RUNS)
	DBCERT_OPTIM=1 node tests/test_differential.mjs $(QUERIES) $(SEED)

# The library in headless Chromium, through Playwright (D53): the corpus
# and library calls give what they give under Node.js, and a precompiled
# query runs under a Content-Security-Policy.  It needs Playwright and its
# Chromium: npm ci --prefix tests, then npx playwright install chromium
# from tests/, once.
test-browser: dbcert.js lib/index.mjs
	node tests/test_browser.mjs

# The npm package (D55): packed with npm pack, installed in an empty
# project, and used from an ES module, from CommonJS and from TypeScript.
# It needs npm and TSC.
test-package: dbcert.js lib/index.mjs
	node tests/test_package.mjs $(TSC)

# What the soundness theorem rests on: Rocq's Print Assumptions, after
# make.  The README explains the list.
assumptions: proofextr
	printf '%s\n' 'From DBCert Require Import theories.ToEJson.' \
	  'Print Assumptions sql_query_to_imp_no_opt_is_sound.' | rocq repl -q -R . DBCert

# The library, src/lib/index.mts, in TypeScript (DECISIONS D43).  It
# needs dbcert.js at run time, not to build.
TSC=tsc

.PHONY: lib
lib: lib/index.mjs

lib/index.mjs: lib/index.mts lib/tsconfig.json runtime/loader.d.mts
	$(TSC) -p lib

# Install dbcert
BIN=$(dir $(shell which ocamlopt))

install: cli
	cp $(PROGRAM) $(BIN)

# Clean everything
clean: Makefile.coq
	$(MAKE) -f Makefile.coq cleanall
	$(MAKE) -C extraction cleanall
	rm -f $(PROGRAM)
	rm -f $(TESTPROGRAM)
	rm -f dbcert.js dbcert.byte test_compile_sql.js test_compile_sql.byte
	rm -f lib/index.mjs lib/index.d.mts
	rm -f Makefile.coq
	rm -f Makefile.coq.conf
	rm -f _CoqProject

# Generate _CoqProject and Makefile.coq
Makefile.coq Makefile.coq.conf: _CoqProject $(FILES)
	rocq makefile -f _CoqProject $(FILES) -o Makefile.coq INSTALLDEFAULTROOT = DBCert

_CoqProject: Makefile.conf _CoqProject.base
	cp _CoqProject.base _CoqProject
ifneq ($(QCERT),)
	(echo " ";) >> _CoqProject
	(echo "-R $(QCERT)/compiler/core Qcert";) >> _CoqProject
endif

package:
	rm -rf ./$(DBNAME)
	mkdir -p ./$(DBNAME)
	cp -R $(QCERT) ./$(DBNAME)/qcert
	(echo 'JAVASCRIPT=yes') > ./$(DBNAME)/qcert/Makefile.config
	rm -rf ./$(DBNAME)/qcert/.git
	rm -rf ./$(DBNAME)/qcert/ocaml/_build
	rm -rf ./$(DBNAME)/qcert/ocaml/_build_js
	rm -rf ./$(DBNAME)/qcert/test/sql/tpc
	cp -R ./datacert ./$(DBNAME)/datacert
	cp -R ./extraction ./$(DBNAME)/extraction
	cp -R ./jsql ./$(DBNAME)/jsql
	cp -R ./tests ./$(DBNAME)/tests
	rm ./$(DBNAME)/tests/unit.sql
	rm ./$(DBNAME)/tests/simple/*ala.json
	rm ./$(DBNAME)/tests/simple/*ala.sql
	rm ./$(DBNAME)/jsql/poc/Test.v
	cp -R ./runtime ./$(DBNAME)/runtime
	cp ./dbcertRun.js ./$(DBNAME)
	cp Makefile Makefile.coq.local _CoqProject.base ./$(DBNAME)
	cp README.package ./$(DBNAME)/README.md
	cp dbcert.docker ./$(DBNAME)
	(echo '## Qcert') >> ./$(DBNAME)/Makefile.conf
	(echo 'QCERT=./qcert') >> ./$(DBNAME)/Makefile.conf
	(echo '') >> ./$(DBNAME)/Makefile.conf
	(echo '## DataCert') >> ./$(DBNAME)/Makefile.conf
	(echo 'VERSION=1.0') >> ./$(DBNAME)/Makefile.conf
	(echo 'NAME=datacert-$(VERSION)') >> ./$(DBNAME)/Makefile.conf
	(echo '') >> ./$(DBNAME)/Makefile.conf
	(echo '## DBCERT') >> ./$(DBNAME)/Makefile.conf
	(echo 'DBVERSION=1.0') >> ./$(DBNAME)/Makefile.conf
	(echo 'DBNAME=db-$(DBVERSION)') >> ./$(DBNAME)/Makefile.conf
	(echo '') >> ./$(DBNAME)/Makefile.conf
	(echo '.PHONY: qcert') >> ./$(DBNAME)/Makefile.conf
	$(MAKE) -C ./$(DBNAME) cleanall
ifneq ($(TEST),)
	$(MAKE) -C ./$(DBNAME) all
	$(MAKE) -C ./$(DBNAME) test
	$(MAKE) -C ./$(DBNAME) cleanall
endif
	tar cvfz ./$(DBNAME).tar.gz ./$(DBNAME)


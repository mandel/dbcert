/*
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 * http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

// The interface of dbcert.js, the compiler built with js_of_ocaml:
// compileSQL returns { ok } or { error } and never throws, and what it
// returns runs.  The golden-file comparison of the JavaScript build is
// test_compile_sql.js; this file checks what that one cannot see from
// OCaml.  Run from the src/ directory:  node tests/test_dbcert_js.js

const assert = require('assert');
const fs = require('fs');
const path = require('path');

const src = path.join(__dirname, '..');
const dbcert = require(path.join(src, 'dbcert.js'));

async function main() {
  // The runtime is made of ES modules.
  const { queryExec } = await import(path.join(src, 'runtime', 'queryExec.mjs'));
  const { loadQuery, moduleSource } = await import(path.join(src, 'runtime', 'loader.mjs'));

  const moduleExports = 'module.exports = { query };\n';
  const org1 = 'create table employees (name text, age int);\n' +
               'select name from employees;';

  let checks = 0;
  function check(name, f) {
    f();
    checks++;
    console.log('ok   ' + name);
  }

  // Evaluate compiled code the way dbcert -link and dbcertRun.js do: the
  // runtime, then the query, as a CommonJS module.
  function load(js) {
    const module = { exports: {} };
    new Function('module', dbcert.runtime + js + moduleExports)(module);
    return module.exports.query;
  }

  check('exports compileSQL and runtime', () => {
    assert.strictEqual(typeof dbcert.compileSQL, 'function');
    assert.strictEqual(typeof dbcert.runtime, 'string');
    assert.ok(dbcert.runtime.length > 0);
  });

  check('compileSQL matches the golden file of simple_org1', () => {
    const r = dbcert.compileSQL(org1);
    assert.deepStrictEqual(Object.keys(r), ['ok']);
    const golden = fs.readFileSync(path.join(src, 'tests/golden/simple_org1.js'), 'utf8');
    assert.strictEqual(r.ok + moduleExports, golden);
  });

  check('the compiled query runs and gives the golden result', () => {
    const query = load(dbcert.compileSQL(org1).ok);
    const db = JSON.parse(fs.readFileSync(path.join(src, 'tests/simple/db1.json'), 'utf8'));
    // The .run golden files prefix each result with the name of its query.
    const golden = fs.readFileSync(path.join(src, 'tests/golden/simple_org1.run'), 'utf8');
    assert.strictEqual('simple_org1.js: ' + JSON.stringify(queryExec(query, db)) + '\n', golden);
  });

  const db1 = JSON.parse(fs.readFileSync(path.join(src, 'tests/simple/db1.json'), 'utf8'));
  const run1 = fs.readFileSync(path.join(src, 'tests/golden/simple_org1.run'), 'utf8');

  check('loadQuery gives a query that runs to the golden result', () => {
    const query = loadQuery(dbcert.compileSQL(org1).ok, dbcert.runtime);
    assert.strictEqual('simple_org1.js: ' + JSON.stringify(queryExec(query, db1)) + '\n', run1);
  });

  check('loadQuery leaves nothing in the global scope', () => {
    loadQuery(dbcert.compileSQL(org1).ok, dbcert.runtime);
    // query is the compiled function; the others are Q*cert runtime functions.
    for (const name of ['query', 'distinct', 'array', 'DAY']) {
      assert.ok(!(name in globalThis), name);
    }
  });

  check('loadQuery and moduleSource refuse what is not text', () => {
    assert.throws(() => loadQuery(undefined, dbcert.runtime), TypeError);
    assert.throws(() => loadQuery(dbcert.compileSQL(org1).ok, null), TypeError);
    assert.throws(() => moduleSource({}, dbcert.runtime), TypeError);
  });

  // The precompiled mode: the module is written ahead of time and imported.
  const os = require('os');
  const url = require('url');
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'dbcert-esm-'));
  try {
    const file = path.join(dir, 'org1.mjs');
    fs.writeFileSync(file, moduleSource(dbcert.compileSQL(org1).ok, dbcert.runtime));
    const { query } = await import(url.pathToFileURL(file).href);
    check('a module from moduleSource runs to the golden result', () => {
      assert.strictEqual('simple_org1.js: ' + JSON.stringify(queryExec(query, db1)) + '\n', run1);
    });
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }

  check('a computed NULL comes back as null', () => {
    const run = (sql) => queryExec(
      loadQuery(dbcert.compileSQL('create table t (a int, s text);\n' + sql).ok, dbcert.runtime),
      { t: [ { a: { $nat: 1 }, s: 'x' } ] });
    // Before D39 these came back as true and 0.
    assert.deepStrictEqual(run('select null as g from t;'), [ { g: null } ]);
    assert.deepStrictEqual(run('select a + null as x from t;'), [ { x: null } ]);
  });

  check('non-ASCII string literals survive the round trip', () => {
    const r = dbcert.compileSQL("create table t (a text);\nselect a from t where a = 'héllo ☃';");
    assert.ok(r.ok.includes('héllo ☃'));
  });

  for (const [name, sql, message] of [
    ['no query', 'create table t (a int);', 'No query to compile'],
    ['two queries', 'create table t (a int);\nselect a from t;\nselect a from t;', null],
    ['a syntax error', 'select from', 'At offset 7: syntax error.'],
    ['an unsupported query', 'create table t (a int, b int);\nselect a + b from t group by a + b;', null],
    ['a number', 42, 'compileSQL: the argument must be a string'],
    ['no argument', undefined, 'compileSQL: the argument must be a string'],
  ]) {
    check('compileSQL returns an error for ' + name, () => {
      const r = dbcert.compileSQL(sql);
      assert.deepStrictEqual(Object.keys(r), ['error']);
      assert.strictEqual(typeof r.error, 'string');
      if (message !== null) assert.strictEqual(r.error, message);
    });
  }

  check('compileSQL is repeatable', () => {
    assert.strictEqual(dbcert.compileSQL(org1).ok, dbcert.compileSQL(org1).ok);
  });

  console.log('\n' + checks + ' checks, 0 failures');
}

main();

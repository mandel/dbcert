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
    ['no query', 'create table t (a int);', 'No query to compile: the text holds none.'],
    ['two queries', 'create table t (a int);\nselect a from t;\nselect a from t;', null],
    ['a syntax error', 'select from;', 'Syntax error at line 1, column 8, at "from".'],
    ['a missing ;', 'create table t (a int);\nselect a\n  from t',
     'The text ends inside the statement that starts at line 2, column 1: a statement ends with ;.'],
    ['an unterminated string', "create table t (s text);\nselect s from t where s = 'x;",
     'Lexing error at line 2, column 27: the string that starts there is not closed before the end of the line. A string cannot span lines: write \\n for a newline in it.'],
    ['an unexpected character', 'create table t (a int);\nselect a from t where a = $1;',
     "Lexing error at line 2, column 27: unexpected character '$'."],
    ['an unknown table', 'create table t (a int);\nselect a from u;',
     'Unknown table u: no CREATE TABLE declares it.'],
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

  // compile(): the code, the result's columns and the schema.
  const schema = 'create table t (a int, my_col int, s text, f bool);\n' +
                 'create table u (z text);\n';
  const n = x => ({ $nat: x });
  const db = { t: [{ a: n(7), my_col: n(2), s: 'x', f: true },
                   { a: n(3), my_col: null, s: 'y', f: false }],
               u: [{ z: 'w' }] };

  check('compile returns the same code as compileSQL', () => {
    const r = dbcert.compile(org1);
    assert.deepStrictEqual(Object.keys(r), ['ok']);
    assert.deepStrictEqual(Object.keys(r.ok), ['code', 'columns', 'tables']);
    assert.strictEqual(r.ok.code, dbcert.compileSQL(org1).ok);
  });

  check('compile reports the schema, in declaration order', () => {
    assert.deepStrictEqual(dbcert.compile(schema + 'select a from t;').ok.tables, {
      t: [{ name: 'a', type: 'int' }, { name: 'my_col', type: 'int' },
          { name: 's', type: 'text' }, { name: 'f', type: 'bool' }],
      u: [{ name: 'z', type: 'text' }],
    });
  });

  check('compile returns the same errors as compileSQL', () => {
    for (const sql of [schema, 'select from', schema + "select a from t where s < 'b';", 42]) {
      assert.deepStrictEqual(dbcert.compile(sql).error,
                             dbcert.compileSQL(sql).error.replace(/^compileSQL:/, 'compile:'));
    }
  });

  // [query, the result's column names, in order, and their types]
  for (const [sql, names, types] of [
    ['select a from t;', ['a'], ['int']],
    ['select x.a from t x;', ['a'], ['int']],
    ['select a as my_name from t;', ['my_name'], ['int']],
    ['select my_col from t;', ['my_col'], ['int']],
    ['select s, f from t;', ['s', 'f'], ['text', 'bool']],
    ['select a + my_col from t;', ['a + my_col'], ['int']],
    ['select count(*) from t;', ['count(*)'], ['int']],
    ['select - a from t;', ['- a'], ['int']],
    ['select f, count(*) as c from t group by f;', ['f', 'c'], ['bool', 'int']],
    ['table t;', ['a', 'my_col', 's', 'f'], ['int', 'int', 'text', 'bool']],
    ['select * from t;', ['a', 'my_col', 's', 'f'], ['int', 'int', 'text', 'bool']],
    ['select * from t x, u;', ['a', 'my_col', 's', 'f', 'z'], ['int', 'int', 'text', 'bool', 'text']],
    ['select q.y from (select a from t) q(y);', ['y'], ['int']],
    ['select a from t union select my_col from t;', ['a'], ['int']],
    ['select a, s from t except select my_col, s from t;', ['a', 's'], ['int', 'text']],
  ]) {
    check('compile names the columns of ' + sql, () => {
      const c = dbcert.compile(schema + sql).ok;
      assert.deepStrictEqual(c.columns.map(col => col.name), names);
      assert.deepStrictEqual(c.columns.map(col => col.type), types);
      // The keys are exactly the properties of the rows the code returns.
      const query = loadQuery(c.code, dbcert.runtime);
      const raw = query(Object.fromEntries(Object.entries(db).map(([t, rows]) =>
        [t, { $coll: rows.map(r => Object.fromEntries(Object.entries(r).map(([k, v]) =>
          [t + '.' + k, v === null ? { $right: null } : { $left: typeof v === 'object' ? BigInt(v.$nat) : v }]))),
              $length: rows.length }])));
      assert.ok(raw.$length > 0, 'the query returned no row to check');
      for (const row of raw.$coll) {
        assert.deepStrictEqual(Object.keys(row).sort(), c.columns.map(col => col.key).sort());
      }
      // queryExec, given the columns, names them as the query does.
      for (const row of queryExec(query, db, c.columns)) {
        assert.deepStrictEqual(Object.keys(row), names);
      }
    });
  }

  check('queryExec with columns keeps names that contain _', () => {
    const c = dbcert.compile(schema + 'select my_col, a as a_b from t where a = 7;').ok;
    const q = loadQuery(c.code, dbcert.runtime);
    assert.deepStrictEqual(queryExec(q, db, c.columns), [{ my_col: n(2), a_b: n(7) }]);
    // Without them, the old guess cuts at the last _ (DECISIONS D37).
    assert.deepStrictEqual(queryExec(q, db), [{ col: n(2), b: n(7) }]);
  });

  // js_of_ocaml's own string conversions lose U+10FC00 to U+10FFFF going
  // in and U+D7FF coming out; dbcert.js uses the engine's (DECISIONS D49).
  check('text reaches the compiler and comes back unchanged, at the edges of the surrogates', () => {
    for (const s of ['\uD7FF', '\u{10FC00}', '\u{10FFFF}', '\uE000', '\u{1F600}']) {
      const r = dbcert.compile('create table t (s text);\nselect s from t where s = \'' + s + '\';');
      assert.ok(r.ok.code.includes(s), JSON.stringify(s));
      assert.strictEqual(dbcert.compileSQL('create table t (a int);\nselect a from t where a = \'' + s + '\';').error,
                         "Unsupported: = between integer and text, in a = '" + s + "'. " +
                         'dbcert compares values of the same type only.');
    }
  });

  check('text with a lone surrogate is refused, not altered', () => {
    for (const f of ['compileSQL', 'compile', 'declare']) {
      assert.strictEqual(dbcert[f]('select \uD800;').error, f + ': the SQL is not well-formed Unicode: it has a lone surrogate');
    }
    assert.match(dbcert.prepare('create table t (a int);\nselect a from t where a = ?;', 1,
                                { t: [{ name: 'a', type: 'int' }] }, [{ text: 'x\uDC00' }]).error,
                 /parameter 1 is not well-formed Unicode/);
  });

  console.log('\n' + checks + ' checks, 0 failures');
}

main();

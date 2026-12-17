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

// The test corpus, src/tests, through the library (Phase 5).  Run from
// the src/ directory, after make js lib:
//   node tests/test_corpus.mjs
//
// The golden files hold what the command line made of each corpus file
// (tests/run-golden.sh): for each query, the JavaScript it generated, or
// the message it refused the query with, and for the files with a
// database, the rows dbcertRun.js printed.  The library must agree on all
// three, query by query:
//
// - the code dbcert.js's parse and prepare give, which the library runs,
//   is the golden code, byte for byte;
// - a query the command line refuses, the library refuses, with the same
//   message;
// - DBCert.exec gives the golden rows, from the library's own encoding of
//   the database.

import assert from 'node:assert';
import fs from 'node:fs';
import path from 'node:path';
import url from 'node:url';
import { createRequire } from 'node:module';

const src = path.join(path.dirname(url.fileURLToPath(import.meta.url)), '..');
const { DBCert, SQLError } = await import(path.join(src, 'lib', 'index.mjs'));
const compiler = createRequire(import.meta.url)(path.join(src, 'dbcert.js'));

let checks = 0;
let failures = 0;
function check(name, f) {
  try {
    f();
    checks++;
    console.log('ok   ' + name);
  } catch (e) {
    failures++;
    console.log('FAIL ' + name + '\n     ' + String(e.stack || e).split('\n').slice(0, 4).join('\n     '));
  }
}

// The cases of tests/run-golden.sh: a corpus file, and its database.
const cases = [
  ['simple/org1.sql', 'simple/db1.json'],
  ['simple/org2.sql', 'simple/db1.json'],
  ['simple/org3.sql', 'simple/db1.json'],
  ['simple/org4.sql', 'simple/db1.json'],
  ['simple/org5.sql', 'simple/db1.json'],
  ['null/queries_null.sql', 'null/dbnull.json'],
  ['nested/queries_nested.sql', 'nested/dbnested.json'],
  ['unit.sql', null],
];

const golden = (...p) => path.join(src, 'tests', 'golden', ...p);

/* What the command line printed for each query, in order: the file it
 * wrote the code to, or the message it refused the query with. */
function outcomes(name) {
  return fs.readFileSync(golden(name + '.out'), 'utf8')
    .split(/^-{72}\n/m).slice(1)
    .map(block => {
      const lines = block.replace(/\nCompilation to JavaScript finished\n$/, '\n')
                         .trim().split('\n').filter(l => l !== '');
      const last = lines[lines.length - 1];
      const m = /^Corresponding JS query generated in: (.*)$/.exec(last);
      return m ? { file: m[1] } : { error: last };
    });
}

/* The rows dbcertRun.js printed for each query, by its place in the file.
 * The .run file lists them in the shell's glob order (_1, _10, _2, ...). */
function goldenRows(name) {
  const rows = [];
  for (const l of fs.readFileSync(golden(name + '.run'), 'utf8').trim().split('\n')) {
    const label = l.slice(0, l.indexOf(': '));
    const m = /_(\d+)\.js$/.exec(label.slice(name.length));
    rows[m === null ? 0 : Number(m[1])] = JSON.parse(l.slice(l.indexOf(': ') + 2));
  }
  return rows;
}

const ok = r => { if (r.error !== undefined) throw new SQLError(r.error); return r.ok; };

// Integers in the databases are boxed { $nat: n } for dbcertRun.js; the
// library takes plain numbers.  Column names differ where the old runtime
// guessed them (D37), so rows are compared by their values.
const fromNat = v => v !== null && typeof v === 'object' && '$nat' in v ? v.$nat : v;
const values = row => JSON.stringify(Object.values(row).map(fromNat).map(v => JSON.stringify(v)).sort());

let queries = 0;
let refused = 0;
let ran = 0;
for (const [file, dbFile] of cases) {
  const name = file.replace(/\.sql$/, '').replace(/\//g, '_');
  const sql = fs.readFileSync(path.join(src, 'tests', file), 'utf8');

  check(name + ': each query compiles to the golden code, or is refused with the golden message', () => {
    // As DBCert.exec runs a text: parse it, then prepare each statement
    // against the tables declared before it.
    const { statements } = ok(compiler.parse(sql));
    const expected = outcomes(name);
    const schema = {};
    let q = 0;
    statements.forEach((s, i) => {
      if (s.kind === 'create') { schema[s.table] = s.columns; return; }
      assert.strictEqual(s.kind, 'query');
      const want = expected[q];
      assert.notStrictEqual(want, undefined, 'query ' + q + ' has no golden outcome');
      const r = compiler.prepare(sql, i, schema, []);
      if (want.file !== undefined) {
        assert.strictEqual(r.error, undefined, 'query ' + q + ': ' + r.error);
        const code = fs.readFileSync(golden(want.file), 'utf8');
        assert.strictEqual(r.ok.query.code + 'module.exports = { query };\n', code,
                           'query ' + q + ': not the code of ' + want.file);
      } else {
        assert.strictEqual(r.error, want.error, 'query ' + q);
        refused++;
      }
      q++;
    });
    assert.strictEqual(q, expected.length);
    queries += q;
  });

  if (dbFile === null) continue;
  check(name + ': DBCert.exec gives the golden rows', () => {
    const expected = goldenRows(name);
    const data = JSON.parse(fs.readFileSync(path.join(src, 'tests', dbFile), 'utf8'));
    const db = new DBCert();
    const { statements } = ok(compiler.parse(sql));
    // The statements' text, for exec: the corpus ends each with a ; at
    // the end of a line.
    const texts = [];
    let cur = '';
    for (const line of sql.split('\n')) {
      if (line.trim().startsWith('--')) continue;
      cur += line + '\n';
      if (line.trim().endsWith(';')) { texts.push(cur); cur = ''; }
    }
    assert.strictEqual(texts.length, statements.length);
    const qs = [];
    statements.forEach((s, i) => { if (s.kind === 'create') db.exec(texts[i]); else qs.push(texts[i]); });
    for (const t of Object.keys(db.tables)) {
      db.tables[t] = data[t].map(r => Object.fromEntries(Object.entries(r).map(([k, v]) => [k, fromNat(v)])));
    }
    assert.strictEqual(qs.length, expected.length);
    qs.forEach((q, i) => {
      assert.deepStrictEqual(db.exec(q).map(values).sort(), expected[i].map(values).sort(), q);
      ran++;
    });
  });
}

check('the whole corpus was seen', () => {
  assert.ok(queries > 0 && ran > 0);
  console.log('     ' + queries + ' queries (' + refused + ' refused), ' + ran + ' run on a database');
});

console.log('\n' + checks + ' checks, ' + failures + ' failures');
if (failures > 0) process.exit(1);

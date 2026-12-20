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

// Property tests of the library's marshalling (Phase 5, DECISIONS D49):
// values go from JavaScript into the compiled code, or into dbcert.js as
// parameters, and must come back as they went in.  Run from the src/
// directory, after make js lib and npm ci --prefix tests:
//   node tests/test_properties.mjs [runs]
//
// A failure prints fast-check's shrunk counterexample and the seed that
// reproduces it.

import assert from 'node:assert';
import path from 'node:path';
import url from 'node:url';
import { createRequire } from 'node:module';
import fc from 'fast-check';

const src = path.join(path.dirname(url.fileURLToPath(import.meta.url)), '..');
const { DBCert } = await import(path.join(src, 'lib', 'index.mjs'));

// DBCERT_OPTIM=1 runs every compilation through Q*cert's optimisers
// (dbcert -optim), outside the soundness theorem, to test them: the
// results must be the same.
if (process.env.DBCERT_OPTIM === '1') {
  createRequire(import.meta.url)(path.join(src, 'dbcert.js')).setOptim(true);
  console.log("DBCERT_OPTIM=1: compiling through Q*cert's optimisers");
}

const numRuns = Number(process.argv[2] ?? 100);

let checks = 0;
let failures = 0;
function property(name, prop) {
  try {
    fc.assert(prop, { numRuns });
    checks++;
    console.log('ok   ' + name);
  } catch (e) {
    failures++;
    console.log('FAIL ' + name + '\n     ' + String(e.message).split('\n').slice(0, 12).join('\n     '));
  }
}

// --- Generators

const keywords = new Set([
  'all', 'and', 'any', 'as', 'asc', 'avg', 'by', 'count', 'create', 'delete', 'desc', 'distinct',
  'exists', 'false', 'foreign', 'from', 'group', 'having', 'in', 'insert', 'int', 'integer', 'intersect',
  'into', 'key', 'like', 'max', 'min', 'not', 'null', 'or', 'order', 'primary', 'references', 'select',
  'set', 'sum', 'table', 'text', 'true', 'union', 'update', 'values', 'varchar', 'where', 'except',
  'bool', 'boolean',
]);
// A column SQL can name.  dbcert_row is the library's own (D46).
const name = fc.stringMatching(/^[a-z][a-z0-9_]{0,7}$/)
  .filter(n => !keywords.has(n) && !n.startsWith('dbcert_'));
const type = fc.constantFrom('int', 'text', 'bool');

// Strings: any well-formed text, quotes, backslashes and line ends
// included, which the lexer would need escaped in a literal.
const tricky = fc.constantFrom("'", "\\", '\n', '\t', "\\'", "''", '--', ';', '?', '\u0000', 'é', '😀');
const text = fc.oneof(fc.string({ unit: 'grapheme' }), fc.string({ unit: tricky }));
const int32 = fc.integer({ min: -2147483647, max: 2147483647 });
const safeInt = fc.integer({ min: Number.MIN_SAFE_INTEGER, max: Number.MAX_SAFE_INTEGER });

const valueOf = (t, ints = safeInt) =>
  t === 'int' ? ints : t === 'text' ? text : fc.boolean();

// A table: distinct column names and types, and rows whose values fit
// them, NULL as null or as a missing property.
const absent = Symbol('absent');
const table = (ints = safeInt, minRows = 0) =>
  fc.uniqueArray(name, { minLength: 1, maxLength: 4 })
    .chain(names => fc.tuple(fc.constant(names), fc.array(type, { minLength: names.length, maxLength: names.length })))
    .chain(([names, types]) => fc.record({
      columns: fc.constant(names.map((n, i) => ({ name: n, type: types[i] }))),
      rows: fc.array(
        fc.tuple(...types.map(t => fc.oneof({ weight: 4, arbitrary: valueOf(t, ints) },
                                            fc.constant(null), fc.constant(absent))))
          .map(vs => Object.fromEntries(names.flatMap((n, i) => vs[i] === absent ? [] : [[n, vs[i]]]))),
        { minLength: minRows, maxLength: 12 }),
    }));

const declare = (db, t, columns) =>
  db.exec('create table ' + t + ' (' + columns.map(c => c.name + ' ' + c.type).join(', ') + ');');
// A row as the library gives it back: every column, NULL as null.
const complete = (columns, row) => Object.fromEntries(columns.map(c => [c.name, row[c.name] ?? null]));
// Rows as a sorted list of strings, to compare as multisets; the keys of
// each row sorted, since the order of the columns is not at stake here.
const canon = rows => rows.map(r => JSON.stringify(Object.keys(r).sort().map(k => [k, r[k]]),
                                                   (_k, v) => typeof v === 'bigint' ? v + 'n' : v)).sort();

// --- Properties

property('rows put in db.tables come back from select *', fc.property(table(), ({ columns, rows }) => {
  const db = new DBCert();
  declare(db, 't', columns);
  db.tables.t = rows;
  assert.deepStrictEqual(canon(db.exec('select * from t;')), canon(rows.map(r => complete(columns, r))));
}));

property('integers beyond 2^53 come back as bigints under integers: bigint',
  fc.property(fc.array(fc.option(fc.bigInt({ min: -(2n ** 80n), max: 2n ** 80n }))), vs => {
    const db = new DBCert({ integers: 'bigint' });
    db.exec('create table t (a int);');
    db.tables.t = vs.map(a => ({ a }));
    assert.deepStrictEqual(canon(db.exec('select a from t;')), canon(vs.map(a => ({ a }))));
  }));

property('as numbers, results beyond ±(2^53 − 1) are a RangeError, never rounded',
  fc.property(fc.bigInt({ min: -(2n ** 80n), max: 2n ** 80n }), a => {
    const db = new DBCert();
    db.exec('create table t (a int);');
    db.tables.t = [{ a }];
    const safe = a >= BigInt(Number.MIN_SAFE_INTEGER) && a <= BigInt(Number.MAX_SAFE_INTEGER);
    if (safe) assert.deepStrictEqual(db.exec('select a from t;'), [{ a: Number(a) }]);
    else assert.throws(() => db.exec('select a from t;'), RangeError);
  }));

property('a table parameter comes back from select * from ?',
  fc.property(table(safeInt, 1).filter(({ columns, rows }) =>
    columns.every(c => rows.some(r => r[c.name] !== undefined && r[c.name] !== null))), ({ columns, rows }) => {
    const db = new DBCert();
    assert.deepStrictEqual(canon(db.exec('select * from ?;', [rows])), canon(rows.map(r => complete(columns, r))));
  }));

property('a value parameter comes back from select ? as x',
  fc.property(fc.oneof(int32, text, fc.boolean(), fc.constant(null)), v => {
    const db = new DBCert();
    db.exec('create table t (a int);');
    db.tables.t = [{ a: 1 }];
    assert.deepStrictEqual(db.exec('select ? as x from t;', [v]), [{ x: v }]);
  }));

property('where s = ? keeps the rows whose text equals the parameter',
  fc.property(fc.array(fc.option(fc.string({ unit: tricky, maxLength: 3 }))), fc.string({ unit: tricky, maxLength: 3 }),
    (ss, v) => {
      const db = new DBCert();
      db.exec('create table t (i int, s text);');
      db.tables.t = ss.map((s, i) => ({ i, s }));
      assert.deepStrictEqual(canon(db.exec('select i from t where s = ?;', [v])),
                             canon(ss.flatMap((s, i) => s === v ? [{ i }] : [])));
    }));

property('where a < ? keeps the rows whose integer is less, and no NULL',
  fc.property(fc.array(fc.option(int32)), int32, (as, v) => {
    const db = new DBCert();
    db.exec('create table t (i int, a int);');
    db.tables.t = as.map((a, i) => ({ i, a }));
    assert.deepStrictEqual(canon(db.exec('select i from t where a < ?;', [v])),
                           canon(as.flatMap((a, i) => a !== null && a < v ? [{ i }] : [])));
  }));

property('rows inserted with parameters come back from select *', fc.property(table(int32), ({ columns, rows }) => {
  const db = new DBCert();
  declare(db, 't', columns);
  const insert = 'insert into t values (' + columns.map(() => '?').join(', ') + ');';
  for (const r of rows) db.exec(insert, columns.map(c => r[c.name] ?? null));
  assert.deepStrictEqual(canon(db.exec('select * from t;')), canon(rows.map(r => complete(columns, r))));
}));

property('update ... set c = ? sets exactly the rows WHERE selects',
  fc.property(fc.array(fc.option(int32)), int32, text, (as, bound, v) => {
    const db = new DBCert();
    db.exec('create table t (a int, s text);');
    db.tables.t = as.map(a => ({ a, s: 'old' }));
    const n = db.exec('update t set s = ? where a > ?;', [v, bound]);
    const expected = as.map(a => ({ a, s: a !== null && a > bound ? v : 'old' }));
    assert.strictEqual(n, expected.filter(r => r.s !== 'old' || (r.a !== null && r.a > bound)).length);
    assert.deepStrictEqual(db.tables.t, expected);
  }));

// The code points js_of_ocaml's own conversions lost (D49): U+D7FF, and
// U+10FC00 to U+10FFFF, whose high surrogate is 0xDBFF, with neighbours.
const edge = fc.oneof(
  fc.integer({ min: 0xd7f0, max: 0xd7ff }), fc.integer({ min: 0xe000, max: 0xe00f }),
  fc.integer({ min: 0x10fc00, max: 0x10ffff }), fc.integer({ min: 0x10f800, max: 0x10fbff }),
  fc.constantFrom(0xffff, 0x10000, 0xfffd),
).map(cp => String.fromCodePoint(cp));

property('text at the edges of the surrogates comes back unchanged, as a parameter and as a literal',
  fc.property(fc.string({ unit: edge, minLength: 1, maxLength: 4 }), s => {
    const db = new DBCert();
    db.exec('create table t (i int, s text);');
    db.tables.t = [{ i: 1, s }, { i: 2, s: 'x' }];
    assert.deepStrictEqual(db.exec('select ? as x from t where i = 1;', [s]), [{ x: s }]);
    assert.deepStrictEqual(db.exec("select i from t where s = '" + s + "';"), [{ i: 1 }]);
    assert.deepStrictEqual(db.exec('select i from t where s = ?;', [s]), [{ i: 1 }]);
  }));

property('text that is not well-formed Unicode is refused, not altered',
  fc.property(fc.string({ unit: 'binary' }), s => {
    const db = new DBCert();
    db.exec('create table t (a int);');
    db.tables.t = [{ a: 1 }];
    if (s.isWellFormed()) {
      assert.deepStrictEqual(db.exec('select ? as x from t;', [s]), [{ x: s }]);
    } else {
      assert.throws(() => db.exec('select ? as x from t;', [s]), TypeError);
      assert.throws(() => db.exec("select a from t where '" + s.replace(/[\\']/g, '\\$&') + "' = 'x';"),
                    TypeError);
    }
  }));

console.log('\n' + checks + ' checks, ' + failures + ' failures (' + numRuns + ' runs each)');
if (failures > 0) process.exit(1);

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

// The DBCert class (src/lib/index.mts).  Run from the src/ directory,
// after make js lib:
//   node tests/test_lib.mjs

import assert from 'node:assert';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import url from 'node:url';
import { createRequire } from 'node:module';

const src = path.join(path.dirname(url.fileURLToPath(import.meta.url)), '..');
const { DBCert, SQLError } = await import(path.join(src, 'lib', 'index.mjs'));

let checks = 0;
let failures = 0;
async function check(name, f) {
  try {
    await f();
    checks++;
    console.log('ok   ' + name);
  } catch (e) {
    failures++;
    console.log('FAIL ' + name + '\n     ' + String(e.stack || e).split('\n').slice(0, 3).join('\n     '));
  }
}

const globalsBefore = new Set(Object.getOwnPropertyNames(globalThis));

function sample() {
  const db = new DBCert();
  db.exec('create table t (a int, b int, s text, f bool);');
  db.tables.t = [
    { a: 7, b: 2, s: 'John', f: true },
    { a: 3, b: null, s: 'Ann', f: false },
    { a: null, b: 5, s: null, f: null },
  ];
  return db;
}
const sorted = rows => [...rows].sort((x, y) => JSON.stringify(x) < JSON.stringify(y) ? -1 : 1);

// --- Declaring tables

await check('exec declares tables and returns how many', () => {
  const db = new DBCert();
  assert.strictEqual(db.exec('create table t (a int);\ncreate table u (s text, f bool);'), 2);
  assert.deepStrictEqual(db.tables, { t: [], u: [] });
  assert.deepStrictEqual(db.schema, {
    t: [{ name: 'a', type: 'int' }],
    u: [{ name: 's', type: 'text' }, { name: 'f', type: 'bool' }],
  });
});

await check('exec keeps rows that were set before the table was declared', () => {
  const db = new DBCert();
  db.tables.t = [{ a: 1 }];
  db.exec('create table t (a int);');
  assert.deepStrictEqual(db.exec('select a from t;'), [{ a: 1 }]);
});

await check('a table cannot be declared twice', () => {
  const db = new DBCert();
  db.exec('create table t (a int);');
  assert.throws(() => db.exec('create table t (b int);'), SQLError);
  assert.throws(() => new DBCert().exec('create table u (a int); create table u (a int);'), SQLError);
});

await check('schema is a copy', () => {
  const db = sample();
  db.schema.t.push({ name: 'x', type: 'int' });
  assert.strictEqual(db.schema.t.length, 4);
});

await check('exec declares tables and runs a query in the same text', () => {
  const db = new DBCert();
  assert.deepStrictEqual(db.exec('create table t (a int);\nselect a from t;'), []);
  assert.deepStrictEqual(Object.keys(db.schema), ['t']);
});

await check('exec runs at most one query', () => {
  assert.throws(() => sample().exec('select a from t; select b from t;'), SQLError);
});

// --- Queries and results

await check('result columns are named as the query names them', () => {
  const db = new DBCert();
  db.exec('create table t (my_col int, s text);');
  db.tables.t = [{ my_col: 1, s: 'x' }];
  assert.deepStrictEqual(db.exec('select my_col, my_col + 1 as next_one, s from t;'),
                         [{ my_col: 1, next_one: 2, s: 'x' }]);
  assert.deepStrictEqual(db.exec('select * from t;'), [{ my_col: 1, s: 'x' }]);
  assert.deepStrictEqual(db.exec('select count(*) from t;'), [{ 'count(*)': 1 }]);
});

await check('two result columns with the same name are refused', () => {
  assert.throws(() => sample().exec('select x.a, y.a from t x, t y;'),
                { name: 'SQLError', message: /two columns named a/ });
});

await check('NULL is null both ways, and 0, "" and false are values', () => {
  const db = new DBCert();
  db.exec('create table t (a int, s text, f bool);');
  db.tables.t = [{ a: 0, s: '', f: false }, { a: null, s: null, f: null }, {}];
  assert.deepStrictEqual(db.exec('select a, s, f from t;'), [
    { a: 0, s: '', f: false }, { a: null, s: null, f: null }, { a: null, s: null, f: null }]);
  // The verified encoding of an int NULL carries 0, of a text NULL "":
  // neither may compare equal to them.
  assert.deepStrictEqual(db.exec('select a from t where a = 0;'), [{ a: 0 }]);
  assert.deepStrictEqual(db.exec("select s from t where s = '';"), [{ s: '' }]);
  assert.deepStrictEqual(db.exec('select a + 1 as x from t;'), [{ x: 1 }, { x: null }, { x: null }]);
  assert.deepStrictEqual(db.exec('select f, count(*) as c from t group by f;'),
                         [{ f: false, c: 1 }, { f: null, c: 2 }]);
});

await check('the semantic differences of DATA-MODEL §4 hold through the library', () => {
  const db = sample();
  assert.deepStrictEqual(db.exec('select count(a) as x from t;'), [{ x: 3 }]);
  assert.deepStrictEqual(db.exec('select avg(b) as x from t;'), [{ x: 2 }]);
  assert.deepStrictEqual(db.exec('select sum(b) as x from t where a = 3;'), [{ x: 0 }]);
});

await check('unsupported SQL is an SQLError naming the construct', () => {
  const db = sample();
  for (const [sql, message] of [
    ["select s from t where s < 'B';", /^Unsupported: < between text and text, in s < 'B'/],
    ["select s from t where s like 'J%';", /^Unsupported: LIKE/],
    ['select a / b as x from t;', /^Unsupported: the operator \/\./],
    ['select distinct a from t;', /DISTINCT/],
    ['select a frm t;', /^Syntax error at line 1, column 14, at "t"\.$/],
    ['select a from nowhere;', /./],
  ]) {
    assert.throws(() => db.exec(sql), e => e instanceof SQLError && message.test(e.message), sql);
  }
});

await check('errors point into the caller\'s text, whatever the library adds to it', () => {
  const db = sample();
  // The library compiles the query after the schema's create tables, but
  // the line and column are those of the text exec was given.
  assert.throws(() => db.exec('select a\nfrom t\nwhere a = = 1;'),
                { name: 'SQLError', message: /^Syntax error at line 3, column 11, at "="\.$/ });
  // A parameter is parsed as a literal of its own length.
  assert.throws(() => db.exec("select a from t where s = ? and a = = 1;", ['a long string']),
                { name: 'SQLError', message: /^Syntax error at line 1, column 37, at "="\.$/ });
  assert.throws(() => db.compile("select a from t where s = ? and a = = 1;"),
                { name: 'SQLError', message: /^Syntax error at line 1, column 37, at "="\.$/ });
  // Columns count characters.
  assert.throws(() => db.exec("select a from t where s = 'é' and a = = 1;"),
                { name: 'SQLError', message: /column 39,/ });
});

await check('text that ends inside a statement is refused, not ignored', () => {
  const db = new DBCert();
  assert.throws(() => db.exec('create table t (a int)'),
                { name: 'SQLError',
                  message: 'The text ends inside the statement that starts at line 1, column 1: a statement ends with ;.' });
  assert.deepStrictEqual(db.schema, {});
  db.exec('create table t (a int);');
  assert.throws(() => db.exec('select a from t'), { name: 'SQLError', message: /^The text ends inside/ });
  // A comment after the last statement is fine, with or without a newline.
  assert.deepStrictEqual(db.exec('select a from t; -- all of them'), []);
});

await check('queries the compiler refuses are explained in terms of the query', () => {
  const db = sample();
  for (const [sql, message] of [
    ['select a from u;', 'Unknown table u: no CREATE TABLE declares it.'],
    ['select c from t;', 'Unknown column c: no item of the FROM clause has it.'],
    ['select x.a from t;', 'x.a: there is no table or alias x in the FROM clause.'],
    ['select t.a from t as x;', 't.a: table t is named x in the FROM clause, so write x.a.'],
    ['select a, b from t group by a;',
     'Column b is selected, but it is neither grouped (GROUP BY a) nor inside an aggregate, as in max(b).'],
    ['select a from t union select a, b from t;',
     'The two sides of UNION have different numbers of columns: 1 and 2.'],
  ]) {
    assert.throws(() => db.exec(sql), { name: 'SQLError', message }, sql);
  }
});

// --- Integers

await check('int columns take numbers and bigints', () => {
  const db = new DBCert();
  db.exec('create table t (a int);');
  db.tables.t = [{ a: 1 }, { a: 2n }, { a: -3 }];
  assert.deepStrictEqual(db.exec('select a from t;'), [{ a: 1 }, { a: 2 }, { a: -3 }]);
});

await check('integers beyond 2^53 need bigints, both ways', () => {
  const db = new DBCert();
  db.exec('create table t (a int);');
  db.tables.t = [{ a: 2 ** 60 }];
  assert.throws(() => db.exec('select a from t;'), RangeError);
  db.tables.t = [{ a: 2n ** 60n }];
  assert.throws(() => db.exec('select a from t;'), RangeError);
  const big = new DBCert({ integers: 'bigint' });
  big.exec('create table t (a int);');
  big.tables.t = [{ a: 2n ** 60n }, { a: 1 }];
  assert.deepStrictEqual(big.exec('select a * 4 as x from t;'), [{ x: 2n ** 62n }, { x: 4n }]);
});

// --- Checking rows

await check('rows are checked against the schema', () => {
  const db = new DBCert();
  db.exec('create table t (a int, s text, f bool);');
  for (const [rows, error, message] of [
    [[{ a: '1' }], TypeError, /column a of row 0 of t is int, not "1"/],
    [[{ a: 1.5 }], TypeError, /is int, not 1.5/],
    [[{ s: 1 }], TypeError, /column s of row 0 of t is text, not 1/],
    [[{ f: 0 }], TypeError, /is bool, not 0/],
    [[{ a: { $nat: 1 } }], TypeError, /is int, not an object/],
    [[{ x: 1 }], TypeError, /has a column "x" that the table does not declare/],
    [[null], TypeError, /row 0 of t must be an object/],
    [{}, TypeError, /tables.t must be an array/],
    [undefined, TypeError, /tables.t must be an array/],
  ]) {
    db.tables.t = rows;
    assert.throws(() => db.exec('select a from t;'), e => e instanceof error && message.test(e.message),
                  JSON.stringify(rows));
  }
});

await check('only the tables a query reads are checked', () => {
  const db = sample();
  db.exec('create table u (z int);');
  db.tables.u = [{ z: 'not an int' }];
  assert.deepStrictEqual(db.exec('select a from t where a = 7;'), [{ a: 7 }]);
  assert.throws(() => db.exec('select z from u;'), TypeError);
});

await check('a query sees the rows as they are when it runs', () => {
  const db = sample();
  const q = db.compile('select count(*) as c from t;');
  assert.deepStrictEqual(q(), [{ c: 3 }]);
  db.tables.t.push({ a: 1 });
  assert.deepStrictEqual(q(), [{ c: 4 }]);
});

// --- Parameters

await check('parameters replace ? in order', () => {
  const db = sample();
  assert.deepStrictEqual(db.exec('select s from t where a = ? or b = ?;', [7, 5]),
                         [{ s: 'John' }, { s: null }]);
  assert.deepStrictEqual(db.exec('select a from t where a > ?;', [-1n]), [{ a: 7 }, { a: 3 }]);
  assert.deepStrictEqual(db.exec('select a from t where a = ?;', [null]), []);
});

await check('string parameters may hold any character', () => {
  const db = new DBCert();
  db.exec('create table t (s text);');
  const values = ["O'Neil", 'back\\slash', 'two\nlines', 'tab\there', '?', '-- not a comment', 'été'];
  db.tables.t = values.map(s => ({ s }));
  for (const v of values) {
    assert.deepStrictEqual(db.exec('select s from t where s = ?;', [v]), [{ s: v }], v);
  }
});

await check('? inside a string literal or a comment is not a parameter', () => {
  const db = new DBCert();
  db.exec('create table t (s text);');
  db.tables.t = [{ s: '?' }, { s: 'x' }];
  assert.deepStrictEqual(db.exec("select s from t -- why?\nwhere s = '?';"), [{ s: '?' }]);
  assert.deepStrictEqual(db.exec("select s from t where s = 'it\\'s?' or s = ?;", ['x']), [{ s: 'x' }]);
});

await check('parameters are checked', () => {
  const db = sample();
  assert.throws(() => db.exec('select a from t where a = ?;'), /1 parameter, 0 given/);
  assert.throws(() => db.exec('select a from t where a = ?;', [1, 2]), /1 parameter, 2 given/);
  assert.throws(() => db.exec('select a from t where a = ?;', [1.5]), TypeError);
  assert.throws(() => db.exec('select a from t where a = ?;', [{}]), TypeError);
  assert.throws(() => db.exec('select a from t where a = ?;', [2147483648]),
                { name: 'RangeError', message: /parameter 1 is 2147483648/ });
  assert.deepStrictEqual(db.exec('select a from t where a < ?;', [2147483647]), [{ a: 7 }, { a: 3 }]);
  assert.deepStrictEqual(db.exec('select a from t where a > ?;', [-2147483647n]), [{ a: 7 }, { a: 3 }]);
  assert.throws(() => db.exec('select a from t;', [1]), /0 parameters, 1 given/);
  // A parameter is a literal: its type is checked like one.
  assert.throws(() => db.exec('select a from t where a = ?;', ['7']),
                { name: 'SQLError', message: /= between integer and text/ });
});

// --- Tables as parameters

const emp = [
  { id: 1, dept: 'eng', salary: 100 },
  { id: 2, dept: 'eng', salary: 40 },
  { id: 3, dept: 'ops', salary: 70 },
  { id: 4, dept: 'ops', salary: null },
];

await check('a ? in the place of a table takes an array of rows', () => {
  const db = new DBCert();
  assert.deepStrictEqual(db.exec('select * from ? where salary > ?;', [emp, 50]),
                         [{ id: 1, dept: 'eng', salary: 100 }, { id: 3, dept: 'ops', salary: 70 }]);
  assert.deepStrictEqual(sorted(db.exec('select dept, count(*) as n from ? group by dept;', [emp])),
                         [{ dept: 'eng', n: 2 }, { dept: 'ops', n: 2 }]);
  assert.deepStrictEqual(db.exec('table ?;', [[{ a: 1 }]]), [{ a: 1 }]);
  // in subqueries, with an alias, and next to a declared table
  assert.deepStrictEqual(db.exec('select a from ? where a in (select b from ?);',
                                 [[{ a: 1 }, { a: 2 }], [{ b: 2 }]]), [{ a: 2 }]);
  assert.deepStrictEqual(db.exec('select e.id from ? e, ? d where e.dept = d.name and d.size > 1;',
                                 [emp, [{ name: 'eng', size: 2 }, { name: 'ops', size: 1 }]]),
                         [{ id: 1 }, { id: 2 }]);
  db.exec('create table t (b int);');
  db.tables.t = [{ b: 1 }];
  assert.deepStrictEqual(db.exec('select a from ?, t where a = b;', [[{ a: 1 }, { a: 3 }]]), [{ a: 1 }]);
  // A missing property is NULL; the columns are those of all the rows.
  assert.deepStrictEqual(db.exec('select a, s from ?;', [[{ a: 1 }, { s: 'x' }]]),
                         [{ a: 1, s: null }, { a: null, s: 'x' }]);
  // It is not declared, and leaves db.tables alone.
  assert.deepStrictEqual(Object.keys(db.schema), ['t']);
  assert.deepStrictEqual(Object.keys(db.tables), ['t']);
});

await check('a statement takes a table parameter, compiled per set of columns', () => {
  const db = new DBCert();
  const q = db.compile('select a from ? where a > ?;');
  assert.deepStrictEqual(q([[{ a: 1 }, { a: 5 }], 2]), [{ a: 5 }]);
  assert.deepStrictEqual(q([[{ a: 9, b: 'x' }], 2]), [{ a: 9 }]);
  assert.throws(() => q([[{ b: 1 }], 2]), { name: 'SQLError', message: /^Unknown column a/ });
});

await check('table parameters are checked', () => {
  const db = new DBCert();
  for (const [params, message] of [
    [[[]], /parameter 1 is an empty array, so its columns cannot be told/],
    [[[{ a: null }]], /column a of parameter 1 holds only nulls/],
    [[[{ a: 1 }, { a: 'x' }]], /column a of parameter 1 holds both int and text values/],
    [[5], /parameter 1 is in the place of a table, so it must be an array of rows, not 5/],
    [[[{ a: 1.5 }]], /column a of row 0 of parameter 1 is 1.5/],
    [[[7]], /row 0 of parameter 1 must be an object, not 7/],
  ]) {
    assert.throws(() => db.exec('select a from ?;', params), { name: 'TypeError', message }, String(params));
  }
  // Whether SQL can name a column is the grammar's to say.
  for (const [params, message] of [
    [[[{ 'my col': 1 }]], 'Parameter 1 has a column "my col", which SQL cannot name.'],
    [[[{ select: 1 }]], 'Parameter 1 has a column "select", which SQL cannot name.'],
  ]) {
    assert.throws(() => db.exec('select a from ?;', params), { name: 'SQLError', message }, String(params));
  }
  assert.throws(() => db.exec('select a from ? where a = ?;', [[{ a: 1 }], [1]]),
                { name: 'TypeError', message: /parameter 2 is an array, but its \? is not in the place of a table/ });
  assert.throws(() => db.exec('select a frm ?;', [[{ a: 1 }]]),
                { name: 'SQLError', message: 'Syntax error at line 1, column 14, at "?".' });
});

// --- INSERT, UPDATE and DELETE (unverified: DECISIONS D46)

await check('insert adds rows of literals and parameters, and returns how many', () => {
  const db = new DBCert();
  assert.strictEqual(db.exec("create table t (a int, s text, f bool);\n" +
                             "insert into t values (1, 'x', true), (-2, 'it\\'s', null);\n" +
                             'insert into t (s, a) values (?, ?);', ['two\nlines', 3n]), 3);
  assert.deepStrictEqual(db.tables.t, [
    { a: 1, s: 'x', f: true }, { a: -2, s: "it's", f: null }, { a: 3, s: 'two\nlines', f: null },
  ]);
  assert.deepStrictEqual(db.exec('select a from t where s = ?;', ['two\nlines']), [{ a: 3 }]);
});

await check('insert ... select runs the query through the verified compiler', () => {
  const db = sample();
  db.exec('create table u (n text, x int);');
  assert.strictEqual(db.exec('insert into u (x, n) select a + b, s from t where b > ?;', [0]), 2);
  assert.deepStrictEqual(sorted(db.tables.u), sorted([{ n: 'John', x: 9 }, { n: null, x: null }]));
  assert.throws(() => db.exec('insert into u select s from t;'),
                { name: 'SQLError', message: 'INSERT INTO u: the query gives 1 column, for 2.' });
  assert.throws(() => db.exec('insert into u (x) select s from t;'),
                { name: 'SQLError', message: /column s of the query is text, but column x is int/ });
});

await check('update sets the rows WHERE selects, with three-valued logic', () => {
  const db = sample();
  const before = db.tables.t;
  const untouched = before[0];
  // b < 4 is UNKNOWN for b NULL, and so is the OR: that row is not updated.
  assert.strictEqual(db.exec("update t set a = a * 10, s = ?, f = null where b < 4 or s = 'x';",
                             ['new']), 1);
  assert.deepStrictEqual(db.tables.t, [
    { a: 70, b: 2, s: 'new', f: null },
    { a: 3, b: null, s: 'Ann', f: false },
    { a: null, b: 5, s: null, f: null },
  ]);
  // New array, new objects for the rows that changed, the old ones as they were.
  assert.notStrictEqual(db.tables.t, before);
  assert.deepStrictEqual(untouched, { a: 7, b: 2, s: 'John', f: true });
  assert.strictEqual(db.tables.t[1], before[1]);
  assert.strictEqual(db.exec('update t set b = 0;'), 3);
  assert.deepStrictEqual(db.tables.t.map(r => r.b), [0, 0, 0]);
});

await check('delete removes the rows WHERE selects, or all of them', () => {
  const db = sample();
  assert.strictEqual(db.exec("delete from t where a in (select a from t where s = 'John');"), 1);
  assert.deepStrictEqual(db.tables.t.map(r => r.s), ['Ann', null]);
  assert.strictEqual(db.exec('delete from t where not (a = 3);'), 0);  // UNKNOWN for a NULL
  assert.strictEqual(db.exec('delete from t where exists (select * from ? where c = b);', [[{ c: 5 }]]), 1);
  assert.strictEqual(db.exec('delete from t;'), 1);
  assert.deepStrictEqual(db.tables.t, []);
});

await check('statements run in order, and all of them or none', () => {
  const db = sample();
  assert.deepStrictEqual(db.exec('create table u (a int); insert into u values (1), (2);\n' +
                                 'delete from u where a = 1; select a from u;'), [{ a: 2 }]);
  const rows = db.tables.t;
  assert.throws(() => db.exec('create table v (a int); insert into t (a) values (1);\n' +
                              'update t set a = 2; select nope from t;'),
                { name: 'SQLError', message: /^Unknown column nope/ });
  assert.strictEqual(db.tables.t, rows);
  assert.ok(!('v' in db.schema) && !('v' in db.tables));
  // A syntax error anywhere stops the text before it runs.
  assert.throws(() => db.exec('delete from t; select a frm t;'), 
                { name: 'SQLError', message: /^Syntax error at line 1, column 29, at "t"/ });
  assert.strictEqual(db.tables.t.length, 3);
});

await check('parameters are numbered across the statements of the text', () => {
  const db = new DBCert();
  db.exec('create table t (a int, s text);');
  assert.throws(() => db.exec('insert into t values (?, ?); update t set a = ? where s = ?;',
                              [1, 'x', 'two', 'x']),
                { name: 'SQLError', message: "UPDATE t: column a is int, not 'two' (parameter 3)." });
  assert.throws(() => db.exec('insert into t values (?, ?); delete from t where a = ?;', [1, 'x', [1]]),
                { name: 'TypeError', message: /parameter 3 is an array/ });
  assert.deepStrictEqual(db.tables.t, []);
});

await check('DML errors name the statement, and point into the caller\'s text', () => {
  const db = sample();
  const errors = [
    ['insert into nope values (1);', 'Unknown table nope: no CREATE TABLE declares it.'],
    ['insert into t (a, a) values (1, 2);', 'INSERT INTO t names column a twice.'],
    ['insert into t (z) values (1);', 'INSERT INTO t: table t has no column z.'],
    ["insert into t (a) values ('1');", "INSERT INTO t: column a is int, not '1'."],
    ['insert into t values (1, 2);', 'INSERT INTO t: row 1 of VALUES has 2 values, for 4 columns.'],
    ['insert into t (a) values (b + 1);', 'Syntax error at line 1, column 27, at "b". A value of ' +
     'INSERT ... VALUES is a literal or a ?; to compute values, use INSERT ... SELECT.'],
    ['update t set a = s;', 'UPDATE t: SET a = s gives text, but column a is int.'],
    ['update t set a = 1 +\n  where a = 1;', 'Syntax error at line 2, column 3, at "where".'],
    ['delete from t\nwhere a = ;', 'Syntax error at line 2, column 11, at ";".'],
    ['delete from t where a =;', 'Syntax error at line 1, column 24, at ";".'],
    ['delete t;', 'Syntax error at line 1, column 8, at "t". DELETE is followed by FROM and a ' +
     'table: delete from t where ...;'],
    ["insert into t (s) values ('x);", 'Lexing error at line 1, column 27: the string that starts ' +
     'there is not closed before the end of the line. A string cannot span lines: write \\n for a ' +
     'newline in it.'],
    ['delete from t # where a = 1;', "Lexing error at line 1, column 15: unexpected character '#'."],
    ['delete from t where\n  a = #;', "Lexing error at line 2, column 7: unexpected character '#'."],
    ['delete from t where\n  a = 99999999999;', 'Lexing error at line 2, column 7: the integer ' +
     '99999999999 is too large.'],
    ['UPDATE t SET a = 1;', 'Syntax error at line 1, column 1, at "UPDATE". Keywords are lower case ' +
     'in dbcert: write update.'],
    ['update t set a = 1', 'The text ends inside the statement that starts at line 1, column 1: ' +
     'a statement ends with ;.'],
  ];
  for (const [sql, message] of errors) {
    assert.throws(() => db.exec(sql), { name: 'SQLError', message }, sql);
  }
  assert.throws(() => db.exec("delete from t where s like 'J%';"), { name: 'SQLError', message: /^Unsupported: LIKE/ });
  assert.throws(() => db.compile('delete from t;'),
                { name: 'SQLError', message: 'compile takes a query; run INSERT, UPDATE and DELETE with exec' });
  assert.throws(() => db.precompile('insert into t (a) values (1);'), SQLError);
});

await check('DML keeps to the declared types and the integers option', () => {
  const db = new DBCert({ integers: 'bigint' });
  db.exec('create table t (a int, dbcert_row int);');
  // dbcert.js reads integer literals, and int parameters, into 32 bits
  // (DECISIONS D35); larger integers come in through tables.
  assert.throws(() => db.exec('insert into t values (9007199254740993, 1);'),
                { name: 'SQLError', message: /the integer 9007199254740993 is too large/ });
  db.exec('insert into t values (?, 1), (2, 2);', [5]);
  assert.deepStrictEqual(db.tables.t, [{ a: 5n, dbcert_row: 1n }, { a: 2n, dbcert_row: 2n }]);
  db.tables.t[0].a = 9007199254740993n;
  // The library numbers rows in a column of its own, whatever the table's.
  assert.strictEqual(db.exec('update t set a = dbcert_row + 1 where dbcert_row = 2;'), 1);
  assert.deepStrictEqual(db.exec('select a from t;'), [{ a: 9007199254740993n }, { a: 3n }]);
  assert.throws(() => db.exec('insert into t (a) values (?);', [1.5]), TypeError);
  assert.throws(() => db.exec('insert into t (a) values (?);', ['1']), SQLError);
  assert.throws(() => db.exec('insert into t (a) values (?);', [{}]), TypeError);
  db.tables.t = [{ a: 1, x: 2 }];
  assert.throws(() => db.exec('delete from t where a = 1;'), { name: 'TypeError', message: /column "x"/ });
});

// --- Prepared statements

await check('compile returns a statement', () => {
  const db = sample();
  const q = db.compile('select a from t where b = ?;');
  assert.deepStrictEqual(q([2]), [{ a: 7 }]);
  assert.deepStrictEqual(q([5]), [{ a: null }]);
  assert.deepStrictEqual(db.compile('select s from t where f;'.replace(' where f', ''))().length, 3);
});

await check('compile reports errors that do not depend on parameters at once', () => {
  const db = sample();
  assert.throws(() => db.compile("select a from t where s < ?;"), SQLError);
  assert.throws(() => db.compile('select nope from t where a = ?;'), SQLError);
  assert.throws(() => db.compile('create table u (a int); select a from t;'), SQLError);
  assert.throws(() => db.compile('select a from t; select b from t;'), SQLError);
});

// --- Precompiled mode

await check('precompile writes a module that load runs, without compiling', async () => {
  const db = sample();
  const text = db.precompile('select s, a + 1 as next from t where a = 7;');
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'dbcert-lib-'));
  const file = path.join(dir, 'q.mjs');
  fs.writeFileSync(file, text);
  try {
    const mod = await import(url.pathToFileURL(file).href);
    // A database whose compiler cannot compile, nor give the runtime, runs it.
    const real = createRequire(import.meta.url)('../dbcert.js');
    const other = new DBCert({ compiler: {
      parse: sql => real.parse(sql),
      prepare() { throw new Error('compiled at run time'); },
      runtime: null,
    } });
    other.exec('create table t (a int, b int, s text, f bool);');
    other.tables.t = db.tables.t;
    assert.deepStrictEqual(other.load(mod)(), [{ s: 'John', next: 8 }]);
    const mismatched = new DBCert();
    mismatched.exec('create table t (a int);');
    assert.throws(() => mismatched.load(mod), SQLError);
  } finally {
    fs.rmSync(dir, { recursive: true });
  }
  assert.throws(() => db.precompile('select a from t where a = ?;'), SQLError);
});

// --- Agreement with the golden results

// The golden .run files hold what dbcertRun.js printed for each query on
// the test databases.  The library must give the same rows, with its own
// encoding of the input (typed NULLs, plain numbers).  Column names differ
// where the old guess cut them (D37), so rows are compared by their values.
function statements(sql) {
  const out = [];
  let cur = '';
  for (const line of sql.split('\n')) {
    if (line.trim().startsWith('--')) continue;
    cur += line + '\n';
    if (line.trim().endsWith(';')) { out.push(cur.trim()); cur = ''; }
  }
  return out;
}
const fromNat = v => v !== null && typeof v === 'object' && '$nat' in v ? v.$nat : v;
const values = row => JSON.stringify(Object.values(row).map(fromNat).map(v => JSON.stringify(v)).sort());

for (const [sqlFile, dbFile, golden] of [
  ['simple/org1.sql', 'simple/db1.json', 'simple_org1'],
  ['simple/org2.sql', 'simple/db1.json', 'simple_org2'],
  ['simple/org3.sql', 'simple/db1.json', 'simple_org3'],
  ['simple/org4.sql', 'simple/db1.json', 'simple_org4'],
  ['simple/org5.sql', 'simple/db1.json', 'simple_org5'],
  ['null/queries_null.sql', 'null/dbnull.json', 'null_queries_null'],
  ['nested/queries_nested.sql', 'nested/dbnested.json', 'nested_queries_nested'],
]) {
  await check('the library agrees with golden/' + golden + '.run', () => {
    // One line per query, "<case>[_<i>].js: <rows>", in the shell's glob
    // order (_1, _10, _2, ...), not in query order.
    const expected = [];
    for (const l of fs.readFileSync(path.join(src, 'tests', 'golden', golden + '.run'), 'utf8')
                       .trim().split('\n')) {
      const label = l.slice(0, l.indexOf(': '));
      const m = /_(\d+)\.js$/.exec(label.slice(golden.length));
      expected[m === null ? 0 : Number(m[1])] = JSON.parse(l.slice(l.indexOf(': ') + 2));
    }
    const data = JSON.parse(fs.readFileSync(path.join(src, 'tests', dbFile), 'utf8'));
    const db = new DBCert();
    const queries = [];
    for (const s of statements(fs.readFileSync(path.join(src, 'tests', sqlFile), 'utf8'))) {
      if (/^create\s/i.test(s)) db.exec(s); else queries.push(s);
    }
    for (const t of Object.keys(db.tables)) {
      db.tables[t] = data[t].map(r => Object.fromEntries(Object.entries(r).map(([k, v]) => [k, fromNat(v)])));
    }
    assert.strictEqual(queries.length, expected.length);
    queries.forEach((q, i) => {
      assert.deepStrictEqual(db.exec(q).map(values).sort(), expected[i].map(values).sort(), q);
    });
  });
}

await check('the library and the compiler leave nothing in the global scope', () => {
  const added = Object.getOwnPropertyNames(globalThis).filter(k => !globalsBefore.has(k));
  assert.deepStrictEqual(added, []);
});

console.log('\n' + checks + ' checks, ' + failures + ' failures');
if (failures > 0) process.exit(1);

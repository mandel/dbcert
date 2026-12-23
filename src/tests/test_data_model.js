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

// Every behaviour DATA-MODEL.md states, as a check.  The expected values
// are what dbcert does today, not what standard SQL does: where the two
// differ, DATA-MODEL.md §4 says so, and a change here means that table
// must change too.  Run from the src/ directory, after make js:
//   node tests/test_data_model.js

const assert = require('assert');
const path = require('path');

const src = path.join(__dirname, '..');
const dbcert = require(path.join(src, 'dbcert.js'));

const schema = 'create table t (a int, b int, s text, f bool);\n';
const n = x => ({ $nat: x });
const db = { t: [
  { a: n(7), b: n(2), s: 'John', f: true },
  { a: n(3), b: null, s: 'Ann',  f: false },
  { a: null, b: n(5), s: null,   f: null },
] };

// [section of DATA-MODEL.md, query, expected rows or { error: substring }]
const cases = [
  // §2 Results: column names
  ['2', 'select a from t;', [{ a: n(7) }, { a: n(3) }, { a: null }]],
  ['2', 'select x.a from t x;', [{ a: n(7) }, { a: n(3) }, { a: null }]],
  ['2', 'select a as x from t;', [{ x: n(7) }, { x: n(3) }, { x: null }]],
  ['2', 'select a as my_name from t;', [{ my_name: n(7) }, { my_name: n(3) }, { my_name: null }]],
  ['2', 'table t;', db.t],
  ['2', 'select * from t;', db.t],
  ['2', 'select a + b, count(*) from t group by a, b;',
        [{ 'a + b': n(9), 'count(*)': n(1) }, { 'a + b': null, 'count(*)': n(1) }, { 'a + b': null, 'count(*)': n(1) }]],
  ['2', 'select null as g, a + null as x from t where a = 7;', [{ g: null, x: null }]],

  // §3 The accepted subset
  ['3', 'select a + b as x, a - b as y, a * b as z, - a as w from t where a = 7;',
        [{ x: n(9), y: n(5), z: n(14), w: n(-7) }]],
  ['3', 'select s from t where a = 7 or b = 5;', [{ s: 'John' }, { s: null }]],
  ['3', 'select s from t where not (a = 7);', [{ s: 'Ann' }]],
  ['3', "select a from t where s <> 'Ann';", [{ a: n(7) }]],
  ['3', 'select s from t where a > all (select b from t where b < 3);', [{ s: 'John' }, { s: 'Ann' }]],
  ['3', 'select a from t where a >= all (select b from t where b < 3);', [{ a: n(7) }, { a: n(3) }]],
  ['3', 'select a from t where a < any (select b from t);', [{ a: n(3) }]],
  ['3', 'select s from t where (a, b) in (select a, b from t);', [{ s: 'John' }]],
  ['3', 'select s from t where a in (select b from t);', []],
  ['3', 'select q.x from (select a from t) q(x) where q.x > 5;', [{ x: n(7) }]],
  ['3', 'select f, count(*) as c from t group by f having count(*) > 0;',
        [{ f: true, c: n(1) }, { f: false, c: n(1) }, { f: null, c: n(1) }]],

  // §3 Rejected, loudly
  ['3', 'select a / b as x from t;', { error: 'Unsupported: the operator /.' }],
  ['3', 'select a % b as x from t;', { error: 'Unsupported: the operator %.' }],
  ['3', 'select min(a) as x from t;', { error: 'Unsupported: the aggregate min.' }],
  ['3', 'select distinct a from t;', { error: 'Unsupported: SELECT DISTINCT.' }],
  ['3', 'select a from t group by a order by a;', { error: 'Unsupported: ORDER BY.' }],
  ['3', 'select s from t where a = (select b from t where b = 2);',
        { error: 'Unsupported: comparing with a subquery, as in a = (select ...).' }],
  ['3', 'select a from (select a from t);', { error: 'A subquery in FROM needs a name' }],
  ['3', 'select a from (select a from t) q;', { error: 'a: the subquery q does not name its column a with AS' }],
  ['3', 'select a from (select a as a from t) q;', [{ a: n(7) }, { a: n(3) }, { a: null }]],
  ['3', 'select a, a from t;', { error: 'The result has two columns named a: rename one with AS.' }],
  ['3', 'select count(*) as c from t group by a + b;', { error: 'Unsupported: GROUP BY on an expression, a + b.' }],
  ['3', 'select s + s as x from t;', { error: 'Unsupported: + on text, in s + s.' }],
  ['3', 'select sum(s) as x from t;', { error: 'Unsupported: sum of text, in sum(s).' }],
  // §3 Rejected by the check of what the verified semantics defines
  ['3', "select s from t where s < 'B';", { error: "Unsupported: < between text and text, in s < 'B'." }],
  ['3', 'select a from t where s > all (select s from t);', { error: 'Unsupported: > between text and text, in s > ALL (...).' }],
  ['3', "select s from t where s like 'J%';", { error: "Unsupported: LIKE, in s like 'J%'." }],
  ['3', 'select s from t where f = true;', { error: 'Unsupported: = between booleans, in f = true.' }],
  ['3', 'select s from t where a = s;', { error: 'Unsupported: = between integer and text, in a = s.' }],
  ['3', 'select a + s as x from t;', { error: 'Unsupported: + on text, in a + s.' }],
  ['3', 'select a * f as x from t;', { error: 'Unsupported: * on boolean, in a * f.' }],
  ['3', 'select a from t where s in (select a from t);', { error: 'Unsupported: (s) IN (...), comparing text with integer.' }],
  ['3', 'select a from t union select s from t;', { error: 'Unsupported: UNION between a query whose column 1 is integer and one where it is text.' }],
  ['3', 'table t union table t;', { error: 'Unsupported: UNION of queries whose columns are qualified by a table' }],
  ['3', 'select * from t except select * from t;', { error: 'Unsupported: EXCEPT of queries whose columns are qualified by a table' }],
  ['3', 'select a from t where (a, b, s, f) in (table t);', { error: 'Unsupported: (a, b, s, f) IN (...) against a subquery whose columns are qualified by a table' }],
  // §3 ... and what that check lets through
  ['3', 'select a from t where f in (select f from t);', [{ a: n(7) }, { a: n(3) }]],
  ['3', 'select a from t where a = null or a + null = 1;', []],
  ['3', 'select a from t where (a, b, s, f) in (select a, b, s, f from t);', [{ a: n(7) }]],
  ['3', 'select a, count(*) as c from t;', { error: 'Column a is selected next to an aggregate without GROUP BY' }],
  ['3', 'insert into t values (1, 2, \'x\', true);', { error: 'Unsupported: INSERT.' }],
  // §3 Refused with a message that does not name the construct (D52)
  ['3', 'select t.a as x from t t;', { error: 'well_formed_q refused it' }],
  ['3', 'select null + a as x from t;', { error: 'is_translatable_q refused it' }],
  ['3', 'select a - null as x from t where a = 7;', [{ x: null }]],
  ['3', 'select a from t where a in (select null as z from t);', { error: 'comparing integer with boolean' }],
  ['3', 'select a from t where a in (select b from t where true);', { error: 'Syntax error at line 2, column 55, at ")"' }],
  ['3', 'select a from t where (a = 7 or true);', { error: 'Syntax error at line 2, column 37, at ")"' }],
  ['3', 'select a from t where (true or a = 7);', [{ a: n(7) }, { a: n(3) }, { a: null }]],
  ['1', 'SELECT a FROM t;', { error: 'Keywords are lower case in dbcert: write select.' }],
  ['1', 'select a from t group  by a;', { error: 'Write group by with a single space' }],
  ['1', 'select a-1 as x from t;', { error: 'The lexer reads -1 as a negative number' }],
  ['1', "select a from t where s = 'O''Neil';", { error: 'not as two quotes' }],
  ['1', 'select a from t where a = 1.5;', { error: 'dbcert has no decimal numbers' }],
  ['1', 'select 1 as x;', { error: 'A SELECT needs a FROM clause.' }],
  ['1', 'select a from t where f;', { error: 'Syntax error' }],
  ['1', "select a from t where s not like 'J%';", { error: 'Syntax error' }],

  // §4 Accepted, but not standard SQL
  ['4', 'select count(a) as x from t;', [{ x: n(3) }]],
  ['4', 'select avg(b) as x from t;', [{ x: n(2) }]],
  ['4', 'select count(*) as x from t where a = 100;', []],
  ['4', 'select sum(b) as x from t where a = 100;', []],
  ['4', 'select sum(b) as x from t where a = 3;', [{ x: n(0) }]],
  ['4', 'select a from t union select b from t;',
        [{ a: n(7) }, { a: n(3) }, { a: null }, { a: n(2) }, { a: null }, { a: n(5) }]],
  ['4', 'select a from t intersect select b from t;', [{ a: null }]],
  ['4', 'select a from t except select b from t;', [{ a: n(3) }, { a: n(7) }]],
  ['4', 'select a from t intersect select a from t where a = 7;', [{ a: n(7) }]],
  ['4', 'select a, max(b) as x from t where a = 3 group by a;', [{ a: n(3), x: n(0) }]],
  ['4', 'select a from t group by a having max(b) = 0;', [{ a: n(3) }]],
  ['4', 'select s from t where (a, s) not in (select b, s from t where a = 3);', []],
  // §3 Grammar: the precedence of the set operations (D51)
  ['3', 'select a from t except select a from t where a = 7 union select a from t where a = 7;',
        [{ a: n(3) }, { a: null }, { a: n(7) }]],
  ['3', 'select a from t where a = 7 intersect select a from t where a = 3 union select a from t where a = 3;',
        [{ a: n(3) }]],
];

async function main() {
  const { loadQuery } = await import(path.join(src, 'runtime', 'loader.mjs'));
  const { queryExec } = await import(path.join(src, 'runtime', 'queryExec.mjs'));
  let failures = 0;
  for (const [section, sql, expected] of cases) {
    const r = dbcert.compile(schema + sql);
    try {
      if (expected.error !== undefined) {
        assert.ok(r.error !== undefined, 'compiled, expected an error');
        assert.ok(r.error.includes(expected.error), r.error.slice(0, 120));
      } else {
        assert.ok(r.ok !== undefined, r.error);
        const rows = queryExec(loadQuery(r.ok.code, dbcert.runtime), db, r.ok.columns);
        assert.deepStrictEqual(rows, expected);
      }
      console.log('ok   §' + section + ' ' + sql);
    } catch (e) {
      failures++;
      console.log('FAIL §' + section + ' ' + sql + '\n     ' + e.message.split('\n')[0]);
    }
  }

  // §2 Integers: inputs must be { $nat: n }; results beyond 2^53 are refused.
  const square = loadQuery(dbcert.compileSQL('create table t (a int);\nselect a * a as x from t;').ok,
                           dbcert.runtime);
  const plus = loadQuery(dbcert.compileSQL('create table t (a int);\nselect a + 1 as x from t;').ok,
                         dbcert.runtime);
  const extra = [
    ['an integer result beyond 2^53 is a RangeError',
     () => assert.throws(() => queryExec(square, { t: [{ a: n(100000000) }] }), RangeError)],
    ['a plain JSON number as an integer is not checked, and fails at run time',
     () => assert.throws(() => queryExec(plus, { t: [{ a: 7 }] }), TypeError)],
    ['constraints are not enforced', () => {
      const q = loadQuery(dbcert.compileSQL(
        'create table u (a int not null primary key, s varchar(3));\nselect a, s from u;').ok, dbcert.runtime);
      const rows = [{ a: null, s: 'toolong' }, { a: n(1), s: 'x' }, { a: n(1), s: 'y' }];
      assert.deepStrictEqual(queryExec(q, { u: rows }), rows);
    }],
  ];

  // §3 One column name, one type: the compiled code names fields without types.
  const names = 'create table t (a int);\ncreate table s (a text);\ncreate table r (a int);\n';
  const namesDb = { t: [{ a: n(1) }], s: [{ a: 'hello' }], r: [{ a: n(5) }] };
  const twoTypes = name => ({ error: 'Unsupported: the column name ' + name + ' is used with two types' });
  const namesCases = [
    ['select * from t as u, s as u;', twoTypes('u.a')],
    ['select t.a as x, s.a as x from t, s;', twoTypes('x')],
    ['select t.a as x, r.a as y from t, r union select * from r, s;', twoTypes('a')],
    ['select * from t as u, r as u;', { error: 'two items named u' }],
    ['select t.a as x, r.a as x from t, r;', { error: 'two columns named x' }],
    ['select v.p, w.q from (select u.a as p from t as u) v, (select u.a as q from s as u) w;',
     [{ p: n(1), q: 'hello' }]],
    // nested queries share no record; the same as with distinct aliases
    ['select u.a from r as u where exists (select u.a from s as u);', [{ a: n(5) }]],
    ['select u.a from r as u where exists (select v.a from s as v);', [{ a: n(5) }]],
    ["select u.a from r as u, t as o where exists (select u.a from s as u where o.a = 1 and u.a = 'hello');",
     [{ a: n(5) }]],
    ["select u.a from r as u, t as o where exists (select u.a from s as u where o.a = 2 and u.a = 'hello');",
     []],
    ["select u.a from r as u, t as o where exists (select v.a from s as v where o.a = 1 and v.a = 'hello');",
     [{ a: n(5) }]],
    ["select u.a from r as u, t as o where exists (select v.a from s as v where o.a = 2 and v.a = 'hello');",
     []],
  ];
  for (const [sql, expected] of namesCases) {
    extra.push([sql, () => {
      const r = dbcert.compile(names + sql);
      if (expected.error !== undefined) {
        assert.ok(r.error !== undefined, 'compiled, expected an error');
        assert.ok(r.error.includes(expected.error), r.error.slice(0, 120));
      } else {
        assert.ok(r.ok !== undefined, r.error);
        const q = loadQuery(r.ok.code, dbcert.runtime);
        assert.deepStrictEqual(queryExec(q, namesDb, r.ok.columns), expected);
      }
    }]);
  }
  extra.push(['a table with a column name of two types is rejected', () => {
    const r = dbcert.compile('create table w (a int, a text);\nselect * from w;');
    assert.ok(r.error !== undefined && r.error.includes(twoTypes('w.a').error), r.error);
  }]);

  for (const [name, check] of extra) {
    try { check(); console.log('ok   §2 ' + name); }
    catch (e) { failures++; console.log('FAIL §2 ' + name + '\n     ' + e.message.split('\n')[0]); }
  }

  const total = cases.length + extra.length;
  console.log('\n' + total + ' checks, ' + failures + ' failures');
  process.exit(failures === 0 ? 0 : 1);
}

main();

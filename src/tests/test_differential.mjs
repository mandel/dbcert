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

// Differential tests: dbcert's results against SQLite's and alasql's
// (Phase 5, DECISIONS D52).  Run from the src/ directory, after make js
// lib and npm ci --prefix tests:
//   node tests/test_differential.mjs [generated queries] [seed] [unqualified queries]
//
// Every query runs on dbcert, through the library, and on SQLite
// (better-sqlite3), on the same tables, and the two must give the same
// rows, as multisets.  The queries are hand-written, below, and generated
// from a seeded random generator over the SQL subset of DATA-MODEL.md §3.
//
// Where dbcert's semantics differs from SQL's (DATA-MODEL.md §4), SQLite
// does not run the query as written but a model of it: the same query,
// with each construct §4 lists replaced by SQL that computes what §4 says
// dbcert does.  count(e) becomes count(*), union becomes union all, and so
// on (renderTerm, renderQuery and the *Model functions below, each naming
// its §4 row).  The models are written from the documentation and the
// verified semantics, never from dbcert's output: a mismatch is a bug in
// dbcert or its runtime, or in the documentation, and is fixed there,
// never by changing a model to fit.  Two constructs SQLite lacks are
// written out the same way, as SQL defines them: pred any/all (...) with
// exists, keeping the three-valued logic, and intersect all/except all
// with row_number().
//
// Those queries qualify every column.  A second generator, at the end,
// leaves names unqualified, over tables whose names clash on purpose,
// and asks less: dbcert may refuse such a query, but must not give it
// rows other than SQLite's.
//
// The generator stays inside what dbcert compiles: it leaves out the few
// constructs DECISIONS D52 lists, which dbcert refuses loudly, so that a
// run tests results rather than finding the same refusals again.
//
// alasql runs the queries whose meaning it shares with SQL: their SQLite
// model, on tables without NULLs, unless the model uses one of the
// constructs listed in alasqlSkips, each with the difference that rules
// it out.  Two of those are alasql bugs, where dbcert and SQLite agree
// with SQL and alasql does not (AlaSQL issues 1414 and 1416): alasql is
// not the reference, SQL is.

import assert from 'node:assert';
import path from 'node:path';
import url from 'node:url';
import { createRequire } from 'node:module';

const src = path.join(path.dirname(url.fileURLToPath(import.meta.url)), '..');
const require = createRequire(import.meta.url);
const { DBCert } = await import(path.join(src, 'lib', 'index.mjs'));
const Database = require('better-sqlite3');
const alasql = require('alasql');

const generatedCount = Number(process.argv[2] ?? 300);
const seed = Number(process.argv[3] ?? 20261217);
const unqualifiedCount = Number(process.argv[4] ?? 400);

// ---------------------------------------------------------------------------
// The schema, and the tables the queries run on

const schema = {
  t: [['a', 'int'], ['b', 'int'], ['s', 'text'], ['f', 'bool']],
  u: [['c', 'int'], ['d', 'int'], ['e', 'text']],
};
const createSQL = schema => Object.entries(schema)
  .map(([n, cols]) => `create table ${n} (${cols.map(([c, ty]) => c + ' ' + ty).join(', ')});`)
  .join('\n');

// Fixed tables: duplicates, NULLs in every column, values on both sides
// of 0, and rows that match across t and u, with and without NULLs.
const fixed = {
  t: [
    [1, 1, 'a', true], [1, 1, 'a', true], [2, null, 'b', false], [null, 2, null, null],
    [null, null, 'ab', true], [3, -1, 'a', null], [-2, 0, '', false], [0, 3, 'b', true],
  ],
  u: [
    [1, 1, 'a'], [2, null, 'b'], [null, 2, null], [null, null, 'ab'], [4, 4, 'a'], [0, -2, ''], [1, 1, 'a'],
  ],
};
const fixedNoNulls = {
  t: [[1, 1, 'a', true], [1, 1, 'a', true], [2, 5, 'b', false], [3, -1, 'a', false], [-2, 0, '', true], [0, 3, 'b', true]],
  u: [[1, 1, 'a'], [2, 2, 'b'], [4, 4, 'a'], [0, -2, ''], [1, 1, 'a'], [3, 0, 'ab']],
};
const empty = { t: [], u: [] };

// ---------------------------------------------------------------------------
// A seeded random generator (mulberry32), so that a run is reproducible

function rng(s) {
  let a = s >>> 0;
  const next = () => {
    a = (a + 0x6D2B79F5) >>> 0;
    let x = a;
    x = Math.imul(x ^ (x >>> 15), x | 1);
    x ^= x + Math.imul(x ^ (x >>> 7), x | 61);
    return ((x ^ (x >>> 14)) >>> 0) / 4294967296;
  };
  return {
    next,
    int: (lo, hi) => lo + Math.floor(next() * (hi - lo + 1)),
    pick: xs => xs[Math.floor(next() * xs.length)],
    chance: p => next() < p,
  };
}

function randomTables(r, nulls) {
  const v = gen => (nulls && r.chance(0.2) ? null : gen());
  const int = () => v(() => r.int(-2, 3));
  const text = () => v(() => r.pick(['a', 'b', 'ab', '']));
  const bool = () => v(() => r.chance(0.5));
  const rows = (n, row) => Array.from({ length: n }, row);
  // A few rows copied from t to u, so that joins, in and the set
  // operations find matches.
  const t = rows(r.int(0, 6), () => [int(), int(), text(), bool()]);
  const u = rows(r.int(0, 5), () => [int(), int(), text()]);
  for (const row of t) if (r.chance(0.3)) u.push([row[0], row[1], row[2]]);
  return { t, u };
}

// ---------------------------------------------------------------------------
// Running a query on each engine.  Rows are compared as multisets of
// arrays of values, booleans as 1 and 0 (SQLite has no booleans).

const norm = v => (typeof v === 'boolean' ? (v ? 1 : 0) : typeof v === 'bigint' ? Number(v) : v);
const canon = rows => rows.map(row => JSON.stringify(row.map(norm))).sort();

function runDbcert(sql, tables, of = schema) {
  const db = new DBCert();
  db.exec(createSQL(of));
  for (const [n, cols] of Object.entries(of)) {
    db.tables[n] = tables[n].map(row => Object.fromEntries(cols.map(([c], i) => [c, row[i]])));
  }
  return db.exec(sql).map(row => Object.values(row));
}

function runSqlite(sql, tables, of = schema) {
  const db = new Database(':memory:');
  try {
    db.exec(createSQL(of));
    for (const [n, cols] of Object.entries(of)) {
      const insert = db.prepare(`insert into ${n} values (${cols.map(() => '?').join(', ')})`);
      for (const row of tables[n]) insert.run(...row.map(norm));
    }
    return db.prepare(sql).raw().all();
  } finally {
    db.close();
  }
}

function runAlasql(sql, tables) {
  const db = new alasql.Database();
  for (const [n, cols] of Object.entries(schema)) {
    db.exec(`create table ${n}`);
    db.tables[n].data = tables[n].map(row => Object.fromEntries(cols.map(([c], i) => [c, row[i]])));
  }
  return db.exec(sql).map(row => Object.values(row));
}

// ---------------------------------------------------------------------------
// Queries as trees, rendered for dbcert and as SQLite's model of them.
//
// term    {k: 'col', alias, name, ty} | {k: 'int', v} | {k: 'str', v}
//       | {k: 'bool', v} | {k: 'null'} | {k: 'bin', op, l, r} | {k: 'neg', e}
//       | {k: 'agg', f, e, outer}        (e is null for count(*); outer: e has
//                                         only columns of an enclosing query)
// formula {k: 'true'} | {k: 'cmp', op, l, r} | {k: 'and' | 'or', l, r}
//       | {k: 'not', f} | {k: 'in', not, lhs: [term], q} | {k: 'exists', q}
//       | {k: 'quant', op, all, l, q}
// query   {k: 'select', items: [{t, as}], from: [{table | q, alias}],
//          where, group: [term], having}
//       | {k: 'setop', op, l, r, paren}  (paren: parentheses SQL does not need)

let fresh = 0;
const freshName = p => p + '_' + (fresh++);

// What a SQLite model uses that alasql lacks or reads differently (see
// alasqlSkips), recorded as it is rendered.
let used = new Set();

function columnNames(q) {
  return q.k === 'select' ? q.items.map(i => i.as) : columnNames(q.l);
}
const hasAggregate = items => items.some(i => containsAgg(i.t));
function containsAgg(t) {
  switch (t.k) {
    case 'agg': return true;
    case 'bin': return containsAgg(t.l) || containsAgg(t.r);
    case 'neg': return containsAgg(t.e);
    default: return false;
  }
}

function renderTerm(t, d) {
  switch (t.k) {
    case 'col': return t.alias + '.' + t.name;
    case 'int': return t.v < 0 ? `(${t.v})` : String(t.v);
    case 'str': return `'${t.v}'`;
    case 'bool': return String(t.v);
    case 'null': if (d === 'sqlite') used.add('null literals'); return 'null';
    case 'bin': return `(${renderTerm(t.l, d)} ${t.op} ${renderTerm(t.r, d)})`;
    case 'neg': return `-(${renderTerm(t.e, d)})`;
    case 'agg': {
      const e = t.e && renderTerm(t.e, d);
      if (d === 'dbcert') return `${t.f}(${e ?? '*'})`;
      // The size of the group.  An aggregate of an enclosing query's
      // columns is that query's, as in SQL, and so is its group; count(*)
      // would count the subquery's rows, so it counts e's rows instead.
      if (t.outer) used.add("an aggregate of an enclosing query's columns");
      const size = t.outer ? `count(coalesce(${e}, 0))` : 'count(*)';
      switch (t.f) {
        // §4: count(e) is the size of the group, NULLs included.
        case 'count': return size;
        // §4: sum(e) over a group where e is NULL in every row is 0.
        case 'sum': return `coalesce(sum(${e}), 0)`;
        // §4: avg(e) is the sum of the non-NULL values divided, as integers
        // rounding toward 0, by the size of the group, NULLs included.
        case 'avg': used.add('integer division'); return `(coalesce(sum(${e}), 0) / ${size})`;
        // §4: max(e) over a group where e is NULL in every row is 0.
        case 'max': return `coalesce(max(${e}), 0)`;
      }
    }
  }
  throw new Error('renderTerm: ' + t.k);
}

function renderFormula(f, d) {
  switch (f.k) {
    case 'true': return 'true';
    case 'cmp': return `${renderTerm(f.l, d)} ${f.op} ${renderTerm(f.r, d)}`;
    case 'and': case 'or': return `(${renderFormula(f.l, d)} ${f.k} ${renderFormula(f.r, d)})`;
    case 'not': return `not (${renderFormula(f.f, d)})`;
    case 'in': {
      const terms = f.lhs.map(t => renderTerm(t, d));
      const sub = renderQuery(f.q, d);
      if (terms.length > 1 && d === 'sqlite') return tupleInModel(terms, f.not, sub, columnNames(f.q));
      const lhs = terms.length === 1 ? terms[0] : `(${terms.join(', ')})`;
      return `${lhs} ${f.not ? 'not in' : 'in'} (${sub})`;
    }
    case 'exists': return `exists (${renderQuery(f.q, d)})`;
    case 'quant': {
      const l = renderTerm(f.l, d);
      const sub = renderQuery(f.q, d);
      if (d === 'dbcert') return `${l} ${f.op} ${f.all ? 'all' : 'any'} (${sub})`;
      return quantModel(l, f.op, f.all, sub, columnNames(f.q)[0]);
    }
  }
  throw new Error('renderFormula: ' + f.k);
}

// SQLite has no any/all: SQL defines x op any (S) as true if x op s is true
// for some s in S, else UNKNOWN if it is UNKNOWN for some s, else false;
// and x op all (S) as false if x op s is false for some s, else UNKNOWN if
// it is UNKNOWN for some s, else true.  col is the name of S's column.
function quantModel(l, op, all, sub, col) {
  used.add('case over exists');
  const s = freshName('s');
  const some = cond => `exists (select 1 from (${sub}) ${s} where ${cond})`;
  const unknown = some(`(${l} ${op} ${s}.${col}) is null`);
  return all
    ? `(case when ${some(`not (${l} ${op} ${s}.${col})`)} then false when ${unknown} then null else true end)`
    : `(case when ${some(`${l} ${op} ${s}.${col}`)} then true when ${unknown} then null else false end)`;
}

// §4: (l1, ..., ln) in (S) compares the tuple with each row of S, as SQL
// does, except that the comparison is UNKNOWN as soon as the tuple or the
// row has a NULL, unless the two are identical, NULLs included (and then
// it is UNKNOWN too if there is a NULL): SQL makes it false when another
// column differs.  So it is true if a row of S equals the tuple, with no
// NULL; else UNKNOWN if S has a row and the tuple has a NULL, or S has a
// row with a NULL; else false.  With one column, this is SQL's in.
function tupleInModel(terms, not, sub, cols) {
  used.add('case over exists');
  const s = freshName('s');
  const some = cond => `exists (select 1 from (${sub}) ${s}${cond ? ' where ' + cond : ''})`;
  const equal = terms.map((t, i) => `${s}.${cols[i]} = ${t}`).join(' and ');
  const tupleNull = terms.map(t => `${t} is null`).join(' or ');
  const rowNull = cols.map(c => `${s}.${c} is null`).join(' or ');
  const inModel = `(case when ${some(equal)} then true when (${tupleNull}) and ${some('')} then null ` +
    `when ${some(rowNull)} then null else false end)`;
  return not ? `not ${inModel}` : inModel;
}

// §4: intersect and except keep duplicates, like intersect all and except
// all: a row that is m times on the left and n times on the right is
// min(m, n), or max(0, m - n), times in the result, NULLs matching NULLs.
// SQLite has neither: the k-th copy of a row on the left is kept if the
// right has (intersect), or has not (except), a k-th copy of it.  lcols
// and rcols name the columns of each side.
function bagModel(op, l, r, lcols, rcols) {
  used.add('row_number');
  const [x, y] = [freshName('l'), freshName('r')];
  const numbered = (sub, names) => `select ${names.map((n, i) => `${n} as ${lcols[i]}`).join(', ')}, ` +
    `row_number() over (partition by ${names.join(', ')}) as rn_ from (${sub})`;
  const same = lcols.map(c => `${x}.${c} is ${y}.${c}`).join(' and ');
  return `select ${lcols.map(c => `${x}.${c}`).join(', ')} from (${numbered(l, lcols)}) ${x} ` +
    `where ${op === 'except' ? 'not ' : ''}exists (select 1 from (${numbered(r, rcols)}) ${y} ` +
    `where ${same} and ${x}.rn_ = ${y}.rn_)`;
}

function renderQuery(q, d) {
  if (q.k === 'setop') {
    const l = renderQuery(q.l, d);
    const r = renderQuery(q.r, d);
    if (d === 'dbcert') {
      // As few parentheses as SQL needs (intersect binds more tightly than
      // union and except, which are left-associative), and those the
      // generator asked for.
      const prec = op => (op === 'intersect' ? 2 : 1);
      const wrap = (x, sql, need) => (x.k === 'setop' && (need || x.paren) ? `(${sql})` : sql);
      return `${wrap(q.l, l, q.l.k === 'setop' && prec(q.l.op) < prec(q.op))} ${q.op} ` +
        `${wrap(q.r, r, q.r.k === 'setop' && prec(q.r.op) <= prec(q.op))}`;
    }
    // §4: union keeps duplicates.  An operand that is itself a set
    // operation is made a plain select, so that SQLite's compound selects
    // do not regroup it.
    const plain = (x, sql) => {
      if (x.k !== 'setop') return sql;
      used.add('a set operation in from');
      return `select * from (${sql})`;
    };
    if (q.op === 'union') return `${plain(q.l, l)} union all ${plain(q.r, r)}`;
    return bagModel(q.op, l, r, columnNames(q.l), columnNames(q.r));
  }
  const items = q.items.map(i => `${renderTerm(i.t, d)} as ${i.as}`).join(', ');
  const from = q.from.map(it => (it.table ? `${it.table} ${it.alias}` : `(${renderQuery(it.q, d)}) ${it.alias}`)).join(', ');
  let sql = `select ${items} from ${from}`;
  if (q.where) sql += ` where ${renderFormula(q.where, d)}`;
  if (q.group.length > 0) {
    sql += ` group by ${q.group.map(t => renderTerm(t, d)).join(', ')}`;
    if (q.having) sql += ` having ${renderFormula(q.having, d)}`;
  } else if (d === 'sqlite' && hasAggregate(q.items)) {
    // §4: aggregates without group by over no rows give no row.
    used.add('group by a constant');
    sql += ' group by null having count(*) > 0';
  }
  return sql;
}

// ---------------------------------------------------------------------------
// The generator.  Every column reference is qualified by the alias of its
// from item, which is unique, so that the scoping of correlated subqueries
// is not in question.  Sizes are kept small: the generated code grows fast
// with the nesting of conditions (DECISIONS D36).

function generator(r) {
  const intCols = scopes => scopes.flatMap(s => s.cols.filter(c => c.ty === 'int').map(c => ({ k: 'col', alias: s.alias, name: c.name, ty: 'int' })));
  const colsOf = (scopes, ty) => scopes.flatMap(s => s.cols.filter(c => c.ty === ty).map(c => ({ k: 'col', alias: s.alias, name: c.name, ty })));

  // noNull: no null literal, for the select list, where dbcert refuses
  // null + e, null - e and -(null), and types a bare null as a boolean.
  function intTerm(scopes, depth, noNull = false) {
    const cols = intCols(scopes);
    const choice = r.int(0, depth > 0 ? 9 : 5);
    if (choice <= 2 && cols.length) return r.pick(cols);
    if (choice <= 4) return { k: 'int', v: r.int(-2, 3) };
    if (choice === 5) return !noNull && r.chance(0.3) ? { k: 'null' } : (cols.length ? r.pick(cols) : { k: 'int', v: 1 });
    if (choice === 6) return { k: 'neg', e: intTerm(scopes, depth - 1, noNull) };
    return { k: 'bin', op: r.pick(['+', '-', '*']), l: intTerm(scopes, depth - 1, noNull), r: intTerm(scopes, depth - 1, noNull) };
  }
  function textTerm(scopes) {
    const cols = colsOf(scopes, 'text');
    return cols.length && r.chance(0.7) ? r.pick(cols) : { k: 'str', v: r.pick(['a', 'b', 'ab', '']) };
  }
  function termOf(ty, scopes, depth, noNull = false) {
    if (ty === 'int') return intTerm(scopes, depth, noNull);
    if (ty === 'text') return textTerm(scopes);
    const cols = colsOf(scopes, 'bool');
    return cols.length && r.chance(0.8) ? r.pick(cols) : { k: 'bool', v: r.chance(0.5) };
  }

  // trueOk: the condition may be true, which dbcert's parser refuses
  // right before a closing parenthesis (DECISIONS D52).
  function formula(scopes, depth, trueOk = false) {
    const choice = r.int(0, depth > 0 ? 11 : 4);
    if (choice === 0 && trueOk) return { k: 'true' };
    if (choice <= 3) return { k: 'cmp', op: r.pick(['=', '<>', '<', '<=', '>', '>=']), l: intTerm(scopes, 1), r: intTerm(scopes, 1) };
    if (choice === 4) return { k: 'cmp', op: r.pick(['=', '<>']), l: textTerm(scopes), r: textTerm(scopes) };
    if (choice <= 6) return { k: r.pick(['and', 'or']), l: formula(scopes, depth - 1, true), r: formula(scopes, depth - 1) };
    if (choice === 7) return { k: 'not', f: formula(scopes, depth - 1) };
    if (choice === 8) {
      const tys = r.chance(0.7) ? [r.pick(['int', 'int', 'text', 'bool'])] : ['int', r.pick(['int', 'text'])];
      return { k: 'in', not: r.chance(0.4), lhs: tys.map(ty => termOf(ty, scopes, 1)), q: query(scopes, depth - 1, tys) };
    }
    if (choice === 9) return { k: 'exists', q: query(scopes, depth - 1, null) };
    return { k: 'quant', op: r.pick(['=', '<>', '<', '<=', '>', '>=']), all: r.chance(0.5), l: intTerm(scopes, 1), q: query(scopes, depth - 1, ['int']) };
  }

  // A from item: a table, or (rarely) a subquery whose columns are named.
  function fromItem(depth) {
    if (depth > 0 && r.chance(0.15)) {
      const q = select([], depth - 1, null, false);
      const alias = freshName('q');
      return { item: { q, alias }, scope: { alias, cols: q.items.map(i => ({ name: i.as, ty: i.ty })) } };
    }
    const table = r.pick(['t', 'u']);
    const alias = freshName(table);
    return { item: { table, alias }, scope: { alias, cols: schema[table].map(([name, ty]) => ({ name, ty })) } };
  }

  // A select; tys, if given, are the types of its columns.  outer are the
  // scopes of the enclosing queries, for correlation.  outerAgg are those
  // of a grouped query whose having this select is in: its having may
  // aggregate their columns, an aggregate of the enclosing query.
  function select(outer, depth, tys, allowAgg = true, top = false, outerAgg = []) {
    const froms = Array.from({ length: r.chance(0.3) ? 2 : 1 }, () => fromItem(depth));
    const local = froms.map(f => f.scope);
    const scopes = [...local, ...outer];
    const q = { k: 'select', items: [], from: froms.map(f => f.item), where: null, group: [], having: null };
    if (r.chance(0.7)) q.where = formula(scopes, Math.min(depth, 2), top);
    const types = tys ?? Array.from({ length: r.int(1, 3) }, () => r.pick(['int', 'int', 'text', 'bool']));
    const agg = allowAgg && (outerAgg.length > 0 || r.chance(0.3)) && types.includes('int');
    if (!agg) {
      q.items = types.map((ty, i) => ({ t: termOf(ty, scopes, 1, true), as: 'c' + (i + 1), ty }));
      return q;
    }
    // Grouped: the columns of the result are grouping columns and
    // aggregates; the aggregates take columns of this query only, except
    // in having, which may aggregate outerAgg's.
    const groupable = ty => colsOf(local, ty);
    const aggregate = (outerOk = false) => {
      const enclosing = outerOk ? intCols(outerAgg) : [];
      if (enclosing.length && r.chance(0.6)) {
        const col = r.pick(enclosing);
        const e = r.chance(0.6) ? col : { k: 'bin', op: r.pick(['+', '-', '*']), l: col, r: intTerm(outerAgg, 0, true) };
        return { k: 'agg', f: r.pick(['count', 'sum', 'avg', 'max']), e, outer: true };
      }
      const f = r.pick(['count', 'count', 'sum', 'avg', 'max']);
      if (f === 'count' && r.chance(0.5)) return { k: 'agg', f, e: null };
      const cols = intCols(local);
      const e = cols.length ? (r.chance(0.7) ? r.pick(cols) : intTerm(local, 1, true)) : { k: 'int', v: 1 };
      return { k: 'agg', f, e: containsAgg(e) ? r.pick(cols) : e };
    };
    const grouped = outerAgg.length > 0 || r.chance(0.6);
    q.items = types.map((ty, i) => {
      const cols = groupable(ty);
      let t;
      if (ty === 'int') t = grouped && cols.length && r.chance(0.4) ? r.pick(cols) : aggregate();
      else t = grouped && cols.length ? r.pick(cols) : { k: ty === 'text' ? 'str' : 'bool', v: ty === 'text' ? 'a' : true };
      return { t, as: 'c' + (i + 1), ty };
    });
    for (const i of q.items) if (i.t.k === 'col' && !q.group.some(g => g.alias === i.t.alias && g.name === i.t.name)) q.group.push(i.t);
    if (grouped && q.group.length === 0) {
      const cols = [...groupable('int'), ...groupable('text')];
      if (cols.length) q.group.push(r.pick(cols));
    }
    if (q.group.length > 0 && (outerAgg.length > 0 || r.chance(0.4))) {
      q.having = { k: 'cmp', op: r.pick(['=', '<>', '<', '<=', '>', '>=']), l: aggregate(true), r: { k: 'int', v: r.int(-1, 3) } };
    }
    // A subquery in having, which may aggregate this query's columns
    // (AlaSQL issue 1416).  Outside its aggregates it sees only this
    // query's grouping columns, as SQL requires.
    if (q.group.length > 0 && depth > 0 && r.chance(0.25)) {
      const grouping = local.map(s => ({ alias: s.alias, cols: s.cols.filter(c => q.group.some(g => g.alias === s.alias && g.name === c.name)) }));
      const ex = { k: 'exists', q: select([...grouping, ...outer], depth - 1, null, true, false, local) };
      const f = r.chance(0.3) ? { k: 'not', f: ex } : ex;
      q.having = q.having ? { k: r.pick(['and', 'or']), l: q.having, r: f } : f;
    }
    // Without group by, no column may sit next to an aggregate.
    if (q.group.length === 0) q.items = q.items.map(i => (i.t.k === 'agg' ? i : { ...i, t: aggregateOfType(i.ty, aggregate) }));
    return q;
  }
  function aggregateOfType(ty, aggregate) {
    return ty === 'int' ? aggregate() : { k: ty === 'text' ? 'str' : 'bool', v: ty === 'text' ? 'a' : true };
  }

  // A select, or two or three of them joined by set operations, grouped
  // either way.  The operands of a set operation may end up between
  // parentheses, so their conditions are not top-level ones.
  function query(outer, depth, tys, top = false) {
    if (depth > 0 && r.chance(0.2)) {
      const setop = () => r.pick(['union', 'intersect', 'except']);
      const l = select(outer, depth - 1, tys);
      const types = tys ?? l.items.map(i => i.ty);
      let q = { k: 'setop', op: setop(), l, r: select(outer, depth - 1, types), paren: r.chance(0.3) };
      if (r.chance(0.4)) {
        const third = select(outer, depth - 1, types);
        q = r.chance(0.5) ? { k: 'setop', op: setop(), l: q, r: third } : { k: 'setop', op: setop(), l: third, r: q };
      }
      return q;
    }
    return select(outer, depth, tys, true, top);
  }

  return () => query([], 2, null, true);
}

// ---------------------------------------------------------------------------
// The hand-written queries: SQL that SQLite runs as written, or
// { sql, sqlite, row, skip }, where sqlite is the model, row the §4 row
// (or the construct SQLite lacks) it follows, and skip the alasqlSkips
// entries it falls under that its text does not show.

const empty0 = ' group by null having count(*) > 0';
const anyAll = (l, op, all, sub, col, rest = '') => ({
  sql: `select x.a as a from t x where ${rest}${l} ${op} ${all ? 'all' : 'any'} (${sub})${rest ? ')' : ''}`,
  sqlite: `select x.a as a from t x where ${rest}${quantModel(l, op, all, sub, col)}${rest ? ')' : ''}`,
  row: `${op} ${all ? 'all' : 'any'}`,
});
const tupleIn = (terms, not, sub, cols) => ({
  sql: `select x.a as a from t x where (${terms.join(', ')}) ${not ? 'not in' : 'in'} (${sub})`,
  sqlite: `select x.a as a from t x where ${tupleInModel(terms, not, sub, cols)}`,
  row: 'in with a tuple',
});
const bag = (op, l, r, cols) => ({ sql: `${l} ${op} ${r}`, sqlite: bagModel(op, l, r, cols, cols), row: op });
// An unqualified name that is both a name of a select list and a column:
// as in SQLite, the query it is in and then the enclosing ones are
// searched, each for a column of its from before a name of its select.
// alasql does not follow this order.
const alias = (sql, sqlite = sql) => ({ sql, sqlite, row: 'alias resolution', skip: ['a name both an alias and a column'] });

const hand = [
  // Projections, joins, conditions
  'select t.a as x from t',
  'select x.a as a, x.b as b from t x where x.a = x.b',
  'select x.a as a from t x where x.a <> 1',
  'select x.a as a from t x where x.a < x.b or x.b >= 2',
  'select x.a as a, y.c as c from t x, u y where x.a = y.c',
  'select x.a as a, y.c as c from t x, u y where x.a <= y.c and x.s = y.e',
  'select x.a as a, z.a as a2 from t x, t z where x.a = z.b',
  "select x.s as s from t x where x.s = 'a'",
  "select x.s as s from t x where x.s <> ''",
  'select x.f as f from t x',
  'select x.a + x.b as v from t x',
  'select x.a - x.b as v, x.a * x.b as w from t x',
  'select x.a * x.b + x.a - 2 * x.b as v from t x',
  'select -x.a as v from t x',
  'select x.a + null as v from t x',
  "select 3 as v, 'k' as w, true as z from t x",
  // Three-valued logic
  'select x.a as a from t x where x.a = null',
  'select x.a as a from t x where not (x.a = null)',
  'select x.a as a from t x where null = null',
  'select x.a as a from t x where x.a = 1 or x.b = null',
  'select x.a as a from t x where not (x.a = 1 and x.b = null)',
  'select x.a as a from t x where not (x.a > 0 or x.b > 0)',
  'select x.a as a from t x where not (not (x.a > 0))',
  'select x.a as a from t x where x.a + x.b > 1',
  'select x.a as a from t x where x.s = null or x.a - null = 1',
  'select x.a as a from t x where true',
  // in, not in, exists, with and without NULLs
  'select x.a as a from t x where x.a in (select y.c as c from u y)',
  'select x.a as a from t x where x.a not in (select y.c as c from u y)',
  'select x.a as a from t x where x.a not in (select y.c as c from u y where y.c = 1)',
  'select x.a as a from t x where x.a not in (select y.c as c from u y where y.c = 100)',
  'select x.a as a from t x where not (x.a not in (select y.c as c from u y))',
  'select x.a as a from t x where x.s in (select y.e as e from u y)',
  'select x.a as a from t x where x.s not in (select y.e as e from u y)',
  'select x.a as a from t x where x.f in (select z.f as f from t z where z.a = 1)',
  'select x.a as a from t x where exists (select y.c as c from u y where y.c = x.a)',
  'select x.a as a from t x where not (exists (select y.c as c from u y where y.d = x.b))',
  'select x.a as a from t x where exists (select y.c as c from u y where y.c = 100)',
  'select x.a as a from t x where x.a in (select y.c as c from u y where y.d in (select z.b as b from t z))',
  'select x.a as a from t x where x.a in (select y.c as c from u y where y.d = x.b)',
  // in with a tuple (§4)
  tupleIn(['x.a', 'x.b'], false, 'select y.c as c, y.d as d from u y', ['c', 'd']),
  tupleIn(['x.a', 'x.b'], true, 'select y.c as c, y.d as d from u y', ['c', 'd']),
  tupleIn(['x.a', 'x.s'], true, 'select y.c as c, y.e as e from u y', ['c', 'e']),
  tupleIn(['x.s', 'x.a'], true, 'select y.e as e, y.c as c from u y where y.c = 1', ['e', 'c']),
  tupleIn(['x.a', 'x.s'], false, 'select y.c as c, y.e as e from u y where y.c = 1', ['c', 'e']),
  // any and all, as SQL defines them
  anyAll('x.a', '=', false, 'select y.c as c from u y', 'c'),
  anyAll('x.a', '>', true, 'select y.c as c from u y where y.c < 2', 'c'),
  anyAll('x.a', '>=', true, 'select y.c as c from u y', 'c'),
  anyAll('x.a', '<', false, 'select y.d as d from u y', 'd', 'not ('),
  anyAll('x.a', '<>', true, 'select y.c as c from u y where y.c = 100', 'c'),
  anyAll('x.a', '<>', true, 'select y.c as c from u y where y.c = 100', 'c', 'not ('),
  anyAll('x.b', '<=', false, 'select y.d as d from u y where y.c = x.a', 'd'),
  // Subqueries in from
  'select q.v as v from (select x.a + 1 as v from t x) q where q.v > 1',
  'select q.v as v, y.e as e from (select x.a as v from t x where x.a > 0) q, u y where q.v = y.c',
  'select q.v as v from (select x.a as v, x.b as w from t x) q where q.w = 1',
  // Grouping, with count(*), whose meaning is SQL's
  'select x.a as a, count(*) as n from t x group by x.a',
  'select x.s as s, count(*) as n from t x group by x.s having count(*) > 1',
  'select x.a as a, x.s as s, count(*) as n from t x group by x.a, x.s',
  'select x.f as f, count(*) as n from t x group by x.f',
  'select x.a as a from t x group by x.a having count(*) = 2',
  'select x.a as a, count(*) as n from t x, u y where x.a = y.c group by x.a',
  'select x.a as a, max(x.b) as m from t x where x.b > 0 group by x.a',
  'select x.a as a, sum(x.b) as m from t x where x.b = x.b group by x.a',
  // The §4 rows, each against its model
  { sql: 'select count(*) as n from t x', sqlite: 'select count(*) as n from t x' + empty0, row: 'an aggregate without group by over no rows' },
  { sql: 'select count(*) as n from t x, u y where x.a = y.c', sqlite: 'select count(*) as n from t x, u y where x.a = y.c' + empty0, row: 'an aggregate without group by over no rows' },
  { sql: 'select count(*) as n from t x where x.a = 100', sqlite: 'select count(*) as n from t x where x.a = 100' + empty0, row: 'an aggregate without group by over no rows' },
  { sql: 'select sum(x.a) as n from t x where x.a = 100', sqlite: 'select sum(x.a) as n from t x where x.a = 100' + empty0, row: 'an aggregate without group by over no rows' },
  { sql: 'select count(x.a) as n from t x', sqlite: 'select count(*) as n from t x' + empty0, row: 'count(a) counts the NULLs' },
  { sql: 'select x.s as s, count(x.a) as n from t x group by x.s', sqlite: 'select x.s as s, count(*) as n from t x group by x.s', row: 'count(a) counts the NULLs' },
  { sql: 'select avg(x.b) as v from t x', sqlite: 'select coalesce(sum(x.b), 0) / count(*) as v from t x' + empty0, row: 'avg' },
  { sql: 'select x.s as s, avg(x.a) as v from t x group by x.s', sqlite: 'select x.s as s, coalesce(sum(x.a), 0) / count(*) as v from t x group by x.s', row: 'avg' },
  { sql: 'select y.e as e, avg(y.d) as v from u y group by y.e', sqlite: 'select y.e as e, coalesce(sum(y.d), 0) / count(*) as v from u y group by y.e', row: 'avg rounds toward 0' },
  { sql: 'select x.s as s, sum(x.b) as v from t x group by x.s', sqlite: 'select x.s as s, coalesce(sum(x.b), 0) as v from t x group by x.s', row: 'sum of NULLs' },
  { sql: 'select x.a as a, sum(x.a * x.b) as m from t x where x.b = x.b group by x.a', sqlite: 'select x.a as a, coalesce(sum(x.a * x.b), 0) as m from t x where x.b = x.b group by x.a', row: 'sum of NULLs' },
  { sql: 'select x.s as s, max(x.b) as v from t x group by x.s', sqlite: 'select x.s as s, coalesce(max(x.b), 0) as v from t x group by x.s', row: 'max of NULLs' },
  { sql: 'select x.a as a from t x group by x.a having max(x.b) = 0', sqlite: 'select x.a as a from t x group by x.a having coalesce(max(x.b), 0) = 0', row: 'max of NULLs' },
  // Two of alasql's bugs, where dbcert gives SQL's result, as SQLite does.
  // AlaSQL issue 1414: a not in (S) is UNKNOWN, not true, when S has a
  // NULL (alasql runs on tables without NULLs only, so never meets it).
  'select x.a as a from t x where x.a not in (select y.d as d from u y)',
  // AlaSQL issue 1416: an aggregate of an enclosing query's columns is an
  // aggregate of that query, over its group (here, the rows of t with
  // that a), not over the subquery's.
  { sql: 'select x.a as a from t x group by x.a having exists (select y.c as c from u y group by y.c having sum(1 + 0 * x.b) = 2)',
    sqlite: 'select x.a as a from t x group by x.a having exists (select y.c as c from u y group by y.c having coalesce(sum(1 + 0 * x.b), 0) = 2)',
    row: 'sum of NULLs', skip: ["an aggregate of an enclosing query's columns"] },
  { sql: 'select x.a as a from t x group by x.a having exists (select y.c as c from u y group by y.c having count(x.b) = 2)',
    sqlite: 'select x.a as a from t x group by x.a having exists (select y.c as c from u y group by y.c having count(coalesce(x.b, 0)) = 2)',
    row: 'count(a) counts the NULLs', skip: ["an aggregate of an enclosing query's columns"] },
  { sql: 'select x.s as s from t x group by x.s having not exists (select y.c as c from u y where y.e = x.s group by y.c having avg(x.a) >= y.c)',
    sqlite: 'select x.s as s from t x group by x.s having not exists (select y.c as c from u y where y.e = x.s group by y.c having coalesce(sum(x.a), 0) / count(coalesce(x.a, 0)) >= y.c)',
    row: 'avg', skip: ["an aggregate of an enclosing query's columns"] },
  { sql: 'select x.a as a from t x union select y.c as a from u y', sqlite: 'select x.a as a from t x union all select y.c as a from u y', row: 'union' },
  { sql: 'select x.a as a, x.s as s from t x union select y.c as a, y.e as s from u y', sqlite: 'select x.a as a, x.s as s from t x union all select y.c as a, y.e as s from u y', row: 'union' },
  // intersect and except, with duplicates and NULLs on both sides
  bag('intersect', 'select x.a as a, x.b as b from t x', 'select y.c as a, y.d as b from u y', ['a', 'b']),
  bag('except', 'select x.a as a, x.b as b from t x', 'select y.c as a, y.d as b from u y', ['a', 'b']),
  bag('except', 'select y.c as a, y.d as b from u y', 'select x.a as a, x.b as b from t x', ['a', 'b']),
  bag('intersect', 'select x.a as a from t x', 'select y.c as a from u y', ['a']),
  bag('except', 'select x.a as a from t x', 'select y.c as a from u y', ['a']),
  bag('intersect', 'select x.s as s from t x', 'select y.e as s from u y', ['s']),
  bag('except', 'select x.s as s from t x', 'select y.e as s from u y', ['s']),
  bag('intersect', 'select x.a as a, x.s as s from t x', 'select x.a as a, x.s as s from t x where x.a = 1', ['a', 's']),
  {
    sql: 'select x.a as a from t x where x.a in (select y.c as c from u y intersect select z.a as c from t z)',
    sqlite: `select x.a as a from t x where x.a in (${bagModel('intersect', 'select y.c as c from u y', 'select z.a as c from t z', ['c'], ['c'])})`,
    row: 'intersect in a subquery',
  },
  {
    sql: 'select x.a as a from t x where x.a not in (select y.c as c from u y except select z.b as c from t z)',
    sqlite: `select x.a as a from t x where x.a not in (${bagModel('except', 'select y.c as c from u y', 'select z.b as c from t z', ['c'], ['c'])})`,
    row: 'except in a subquery',
  },
  // A column of from before a name of the same select.
  alias('select a as b, count(*) as n from t group by a, b'),
  alias('select count(*) as a from t group by a'),
  alias('select b as a, count(*) as n from t group by b, a having a = 1'),
  alias('select a as k, count(*) as b from t group by a, b having b > 0'),
  // A column of a subquery's from before a name of an enclosing select.
  alias('select a as d from t group by a having 2 = any (select d from u)',
    'select a as d from t group by a having exists (select 1 from u where d = 2)'),
  alias('select a as d from t group by a having a >= all (select d from u where d < 2)',
    'select a as d from t group by a having not exists (select 1 from u where d < 2 and (a >= d) is not true)'),
  alias('select a as c from t group by a having a in (select c from u)'),
  alias('select a as c from t group by a having exists (select e as e from u where c = 4)'),
  alias('select a as d from t group by a having exists (select c as c from u where c in (select a as a from t where d = 2))'),
  alias('select a as v from t group by a having exists (select q.v as w from (select c as v from u) q where v = 4)'),
  alias('select a as c from t group by a having exists (select d as k from u group by d, c having c = 4)'),
  // A name of a select before a column of an enclosing query.
  alias('select a as k from t where exists (select d as a from u group by d having a = 2)'),
  alias('select a as b from t group by a having exists (select d as b from u group by d having b = 4)'),
  // Names of a select list in group by and having, without any clash.
  alias('select a as k, count(*) as n from t group by k having n > 1'),
  // The first of two columns of a name, given with AS, then not.
  alias('select a from (select b as a, a from t) q'),
  alias('select a as k from t group by a having exists (select c as c from u where c = k)'),
];

function handTests() {
  return hand.map(h => (typeof h === 'string' ? { name: 'hand: ' + h, sql: h, sqlite: h } : { name: 'hand, ' + h.row + ': ' + h.sql, ...h }));
}

// ---------------------------------------------------------------------------
// alasql: what it shares with SQL.  It runs a query's SQLite model (so the
// §4 rewrites apply), on tables without NULLs, unless the model uses one of
// these.  A generated model records what it uses as it is rendered; a
// hand-written one, being simpler, is matched against the patterns.

const alasqlSkips = [
  // alasql's / is division of JavaScript numbers, not of integers.
  ['integer division', / \/ /],
  // alasql has no window functions, which the intersect/except model uses.
  ['row_number', /row_number/],
  // The any/all model is a case expression over correlated exists
  // subqueries, which alasql does not evaluate as SQL does.
  ['case over exists', /case when/],
  // The union model of a chain of set operations, select * from (...):
  // alasql does not see the enclosing query's columns from inside a
  // subquery in from, and throws.  (The hand-written queries have no
  // such chain, and the generator's own subqueries in from are not
  // correlated.)
  ['a set operation in from', /^$/],
  // The §4 empty-aggregate model, group by null having count(*) > 0.
  ['group by a constant', /group by null/],
  // alasql's logic is two-valued: where SQL's a = null is UNKNOWN, and
  // so is its negation, alasql's not (a = null) holds.  (So is its
  // not in, AlaSQL issue 1414, which is why it gets no NULLs in tables.)
  ['null literals', /\bnull\b/],
  // AlaSQL issue 1416: alasql takes an aggregate of an enclosing query's
  // columns, in a subquery, over the subquery's group, not over the
  // enclosing query's; SQL, SQLite and dbcert take the latter.
  ["an aggregate of an enclosing query's columns", /^$/],
  // Where a name is both a select list's and a column, alasql takes either.
  ['a name both an alias and a column', /^$/],
];

// ---------------------------------------------------------------------------

let checks = 0;
let nonEmpty = 0;
let failures = 0;
let alasqlRuns = 0;
const alasqlSkipped = new Map();

function compare({ name, sql, model, features }, tables, label, alasqlToo) {
  let expected;
  let actual;
  try {
    expected = canon(runSqlite(model, tables));
  } catch (e) {
    failures++;
    console.log(`FAIL ${name}: SQLite refuses the model: ${e.message}\n     ${model}`);
    return;
  }
  try {
    actual = canon(runDbcert(sql + ';', tables));
    assert.deepStrictEqual(actual, expected);
    checks++;
    if (actual.length > 0) nonEmpty++;
  } catch (e) {
    failures++;
    console.log(`FAIL ${name} on ${label}\n     dbcert: ${sql}\n     sqlite: ${model}\n` +
      `     tables: ${JSON.stringify(tables)}\n     ${actual ? `dbcert gives ${JSON.stringify(actual)}, SQLite ${JSON.stringify(expected)}` : e.message}`);
    return;
  }
  if (!alasqlToo) return;
  const skips = alasqlSkips.filter(([k]) => features.has(k));
  if (skips.length > 0) {
    for (const [k] of skips) alasqlSkipped.set(k, (alasqlSkipped.get(k) ?? 0) + 1);
    return;
  }
  let other;
  try {
    other = canon(runAlasql(model, tables));
    assert.deepStrictEqual(actual, other);
    alasqlRuns++;
  } catch (e) {
    failures++;
    console.log(`FAIL ${name} on ${label}, against alasql\n     ${model}\n` +
      `     tables: ${JSON.stringify(tables)}\n     ${other ? `dbcert gives ${JSON.stringify(actual)}, alasql ${JSON.stringify(other)}` : e.message}`);
  }
}

const tests = handTests();
for (const { name, sql, sqlite, skip = [] } of tests) {
  const features = new Set([...alasqlSkips.filter(([, re]) => re.test(sqlite)).map(([k]) => k), ...skip]);
  const test = { name, sql, model: sqlite, features };
  compare(test, fixed, 'tables with NULLs', false);
  compare(test, fixedNoNulls, 'tables without NULLs', true);
  compare(test, empty, 'empty tables', false);
}

const r = rng(seed);
const next = generator(r);
for (let i = 0; i < generatedCount; i++) {
  const q = next();
  const sql = renderQuery(q, 'dbcert');
  used = new Set();
  const model = renderQuery(q, 'sqlite');
  const test = { name: `generated #${i} (seed ${seed})`, sql, model, features: used };
  compare(test, fixed, 'tables with NULLs', false);
  compare(test, randomTables(r, true), 'random tables with NULLs', false);
  compare(test, randomTables(r, false), 'random tables without NULLs', true);
}

// ---------------------------------------------------------------------------
// Unqualified names.  The tables share column names, and the select lists
// name columns like columns of the same and of other tables, so that what
// a name refers to depends on the order of resolution.

const clashSchema = {
  t: [['a', 'int'], ['b', 'int'], ['c', 'int']],
  u: [['a', 'int'], ['c', 'int'], ['d', 'int']],
  v: [['b', 'int'], ['d', 'int'], ['e', 'int']],
};

function unqualifiedGenerator(r) {
  const anyName = () => r.pick(['a', 'b', 'c', 'd', 'e', 'k']);
  let fresh = 0;
  // A name, most often one that is in scope.
  const name = scope => (scope.length && r.chance(0.85) ? r.pick(scope) : anyName());
  // The items of from in scope, and now and then a name qualified by one.
  const visible = [];
  const ref = scope => (visible.length && r.chance(0.08) ? `${r.pick(visible)}.${name(scope)}` : name(scope));

  function from(depth) {
    if (depth > 0 && r.chance(0.2)) {
      let q = query(depth - 1, [], r.chance(0.5) ? 1 : 2);
      if (q.cols.length === 1 && r.chance(0.2)) {
        const other = query(0, [], 1);
        q = { sql: `${q.sql} union ${other.sql}`, cols: q.cols };
      }
      const as = `q${fresh++}`;
      return { sql: `(${q.sql}) ${as}`, as, cols: q.cols };
    }
    const table = r.pick(Object.keys(clashSchema));
    return { sql: table, as: table, cols: clashSchema[table].map(([c]) => c) };
  }

  function condition(depth, scope) {
    const k = r.int(0, depth > 0 ? 7 : 2);
    if (k === 0) return `${ref(scope)} = ${r.int(0, 3)}`;
    if (k === 1) return `${ref(scope)} ${r.pick(['<', '<=', '=', '<>'])} ${ref(scope)}`;
    if (k === 2) return `${ref(scope)} > ${r.int(0, 2)}`;
    if (k <= 5) return `${k === 5 ? 'not ' : ''}exists (${query(depth - 1, scope, 1).sql})`;
    return `${ref(scope)} ${k === 7 ? 'not ' : ''}in (${query(depth - 1, scope, 1).sql})`;
  }

  // A query, inside enclosing queries whose names are [outer].
  function query(depth, outer, width) {
    const items = [from(depth)];
    if (r.chance(0.1)) items.push(from(0));
    const own = items.flatMap(i => i.cols);
    const inScope = own.length && r.chance(0.7) ? own : [...own, ...outer];
    const depthBefore = visible.length;
    visible.push(...items.map(i => i.as));
    const select = Array.from({ length: width }, () => {
      const col = ref(inScope);
      return { col, as: r.chance(0.5) ? anyName() : null };
    });
    const aliases = select.filter(i => i.as).map(i => i.as);
    const scope = () => {
      const k = r.next();
      if (k < 0.45 || (!aliases.length && !outer.length)) return own;
      if (k < 0.75 && aliases.length) return aliases;
      return outer.length ? outer : own;
    };
    const rendered = select.map(i => (i.as ? `${i.col} as ${i.as}` : i.col));
    const cols = select.map(i => i.as ?? i.col.split('.').pop());
    let tail = '';
    if (r.chance(0.45)) tail += ` where ${condition(depth, scope())}`;
    if (r.chance(0.45)) {
      const group = select.map(i => (i.as && r.chance(0.5) ? i.as : i.col));
      if (r.chance(0.2)) group.push(name(scope()));
      if (width > 1 || outer.length === 0) {
        if (r.chance(0.3)) {
          const as = anyName();
          rendered.push(`count(*) as ${as}`);
          cols.push(as);
          aliases.push(as);
        }
      }
      tail += ` group by ${group.join(', ')}`;
      if (r.chance(0.7)) {
        tail += ` having ${r.chance(0.15) ? 'count(*) > 1' : condition(depth, scope())}`;
      }
    }
    visible.length = depthBefore;
    return { sql: `select ${rendered.join(', ')} from ${items.map(i => i.sql).join(', ')}${tail}`, cols };
  }

  return () => query(2, [], r.int(1, 2)).sql;
}

const clashFixed = {
  t: [[1, 1, 2], [1, 2, 3], [2, 0, 1], [3, null, 0], [null, 3, null]],
  u: [[2, 1, 0], [3, 3, 1], [0, null, 2], [null, 2, 3]],
  v: [[1, 0, 3], [0, 2, 1], [2, 1, null], [3, 3, 2]],
};

function randomClashTables(r) {
  const v = () => (r.chance(0.1) ? null : r.int(0, 3));
  return Object.fromEntries(Object.entries(clashSchema).map(([n, cols]) =>
    [n, Array.from({ length: r.int(0, 5) }, () => cols.map(v))]));
}

function unqualified(count) {
  const r = rng(seed);
  const next = unqualifiedGenerator(r);
  let skipped = 0;
  let refused = 0;
  let equal = 0;
  let nonEmptyEqual = 0;
  let different = 0;
  for (let i = 0; i < count; i++) {
    const sql = next();
    // dbcert's union keeps duplicates (DATA-MODEL.md §4).
    const model = sql.replaceAll(' union ', ' union all ');
    let outcome = 'equal';
    let rows = 0;
    for (const tables of [clashFixed, randomClashTables(r)]) {
      let expected;
      let actual;
      try {
        expected = canon(runSqlite(model, tables, clashSchema));
      } catch {
        outcome = 'skipped';
        break;
      }
      try {
        actual = canon(runDbcert(sql + ';', tables, clashSchema));
      } catch (e) {
        if (e.name === 'SQLError') {
          outcome = 'refused';
          break;
        }
        actual = e.message;
      }
      rows += expected.length;
      try {
        assert.deepStrictEqual(actual, expected);
      } catch {
        outcome = 'different';
        failures++;
        console.log(`FAIL unqualified #${i} (seed ${seed})\n     ${sql}\n     tables: ${JSON.stringify(tables)}\n` +
          `     dbcert gives ${JSON.stringify(actual)}, SQLite ${JSON.stringify(expected)}`);
        break;
      }
    }
    if (outcome === 'skipped') skipped++;
    else if (outcome === 'refused') refused++;
    else if (outcome === 'different') different++;
    else {
      equal++;
      if (rows > 0) nonEmptyEqual++;
    }
  }
  console.log(`\n${count} queries with unqualified names (seed ${seed}): ${skipped} refused by SQLite and skipped, ` +
    `${refused} refused by dbcert, ${equal} equal to SQLite (${nonEmptyEqual} with rows), ${different} different`);
}

unqualified(unqualifiedCount);

console.log(`\n${tests.length} hand-written and ${generatedCount} generated queries (seed ${seed}): ` +
  `${checks} comparisons with SQLite (${nonEmpty} with rows), ${alasqlRuns} with alasql, ${failures} failures`);
if (alasqlSkipped.size) {
  console.log('not run on alasql, by reason (a query can have several): ' +
    [...alasqlSkipped].map(([k, n]) => `${k} ${n}`).join(', '));
}
process.exit(failures ? 1 : 0);

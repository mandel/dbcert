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

// The library in a browser: headless Chromium, through Playwright
// (Phase 5).  Run from the src/ directory, after make js lib and
// npm ci --prefix tests (and, once, npx playwright install chromium from tests/):
//   node tests/test_browser.mjs
//
// The pages are served from src/ by a small static server, as a user
// would serve them: dbcert.js with a <script> tag, the library as an ES
// module.  The checks:
//
// - dbcert.js defines one global, dbcert, and nothing else (D38);
// - without dbcert.js, and outside Node.js, new DBCert() says so;
// - the corpus and a set of library calls give, in Chromium, exactly
//   what they give under Node.js: the rows, the errors, and the tables
//   and schema after them.  Node.js's results are checked by the other
//   suites; this one holds the browser to them;
// - under a Content-Security-Policy that forbids evaluating code
//   (script-src 'self'), compiling at run time fails with an EvalError,
//   and a query from db.precompile, loaded with db.load, runs and gives
//   Node.js's rows (D38);
// - the demo page (src/demo) shows, for each of its examples, the rows,
//   the tables after an INSERT, or the error, and the compiled code,
//   that its own run function gives under Node.js.

import assert from 'node:assert';
import fs from 'node:fs';
import http from 'node:http';
import { createRequire } from 'node:module';
import path from 'node:path';
import url from 'node:url';
import { chromium } from 'playwright';

const src = path.join(path.dirname(url.fileURLToPath(import.meta.url)), '..');
const { DBCert } = await import(path.join(src, 'lib', 'index.mjs'));

let checks = 0;
let failures = 0;
async function check(name, f) {
  try {
    await f();
    checks++;
    console.log('ok   ' + name);
  } catch (e) {
    failures++;
    console.log('FAIL ' + name + '\n     ' + String(e.stack || e).split('\n').slice(0, 6).join('\n     '));
  }
}

/* Runs programs against a DBCert class, in Node.js or, as its source
 * text, in the page: the same function both ways.  A program is a list
 * of steps; each step's outcome is recorded, a thrown error included.
 * Programs and outcomes travel as JSON, with integers that are BigInts
 * written { $bigint: "..." }. */
function runPrograms(DBCert, json) {
  const enc = v => typeof v === 'bigint' ? { $bigint: String(v) }
    : Array.isArray(v) ? v.map(enc)
    : v !== null && typeof v === 'object' ? Object.fromEntries(Object.entries(v).map(([k, x]) => [k, enc(x)]))
    : v;
  const dec = v => Array.isArray(v) ? v.map(dec)
    : v !== null && typeof v === 'object'
      ? ('$bigint' in v ? BigInt(v.$bigint) : Object.fromEntries(Object.entries(v).map(([k, x]) => [k, dec(x)])))
      : v;
  return JSON.stringify(JSON.parse(json).map(p => {
    const db = new DBCert(p.options);
    const out = p.steps.map(s => {
      try {
        if (s.tables !== undefined) {
          for (const [t, rows] of Object.entries(dec(s.tables))) db.tables[t] = rows;
          return 'tables set';
        }
        if (s.compile !== undefined) {
          const f = db.compile(s.compile);
          return s.calls.map(ps => { try { return enc(f(dec(ps))); } catch (e) { return { thrown: e.name, message: e.message }; } });
        }
        return enc(db.exec(s.exec, s.params === undefined ? undefined : dec(s.params)));
      } catch (e) {
        return { thrown: e.name, message: e.message };
      }
    });
    return { name: p.name, out, tables: enc(db.tables), schema: db.schema };
  }));
}

// The corpus, as test_corpus.mjs runs it: each file's statements one by
// one, with its database's rows in place before the first query.
const corpus = [
  ['simple/org1.sql', 'simple/db1.json'],
  ['simple/org2.sql', 'simple/db1.json'],
  ['simple/org3.sql', 'simple/db1.json'],
  ['simple/org4.sql', 'simple/db1.json'],
  ['simple/org5.sql', 'simple/db1.json'],
  ['null/queries_null.sql', 'null/dbnull.json'],
  ['nested/queries_nested.sql', 'nested/dbnested.json'],
  ['unit.sql', null],
];
const fromNat = v => v !== null && typeof v === 'object' && '$nat' in v ? v.$nat : v;
const programs = corpus.map(([file, dbFile]) => {
  const texts = [];
  let cur = '';
  for (const line of fs.readFileSync(path.join(src, 'tests', file), 'utf8').split('\n')) {
    if (line.trim().startsWith('--')) continue;
    cur += line + '\n';
    if (line.trim().endsWith(';')) { texts.push(cur); cur = ''; }
  }
  const creates = texts.filter(t => /^\s*create\s/i.test(t));
  const queries = texts.filter(t => !/^\s*create\s/i.test(t));
  const steps = creates.map(t => ({ exec: t }));
  if (dbFile !== null) {
    const data = JSON.parse(fs.readFileSync(path.join(src, 'tests', dbFile), 'utf8'));
    const tables = {};
    for (const t of creates.map(c => /create\s+table\s+(\w+)/i.exec(c)[1])) {
      tables[t] = data[t].map(r => Object.fromEntries(Object.entries(r).map(([k, v]) => [k, fromNat(v)])));
    }
    steps.push({ tables });
  }
  for (const q of queries) steps.push({ exec: q });
  return { name: file, steps };
});

// The library's API: parameters, table parameters, BigInts, writes,
// compiled statements, and its errors.
const big = n => ({ $bigint: String(n) });
programs.push({
  name: 'library calls',
  steps: [
    { exec: 'create table emp (name text, dept text, salary int, active bool);' +
            ' create table dept (dept text, budget int);' },
    { exec: "insert into emp values ('ann', 'eng', 120, true), ('bob', 'eng', 90, false)," +
            " ('cy', 'ops', 70, true), ('di', null, null, null);" },
    { exec: "insert into dept values ('eng', 1000), ('ops', 300);" },
    { exec: 'select name, salary from emp where salary > ?;', params: [80] },
    { exec: 'select e.name, d.budget from emp e, dept d where e.dept = d.dept and d.budget >= ?;', params: [500] },
    { exec: 'select dept, sum(salary) as total, count(*) as n from emp group by dept;' },
    { exec: 'select name, active from emp where dept in (select dept from dept where budget < 500);' },
    { exec: 'select * from ? where salary > ?;', params: [[{ who: 'x', salary: 10 }, { who: 'y', salary: 60 }], 50] },
    { exec: "update emp set salary = salary + 5 where dept = 'eng';" },
    { exec: "delete from emp where dept = 'ops';" },
    { exec: 'select name, salary from emp;' },
    { compile: 'select name from emp where salary >= ? and salary <= ?;', calls: [[0, 100], [100, 200], [0, 0], [1]] },
    { exec: 'select nosuch from emp;' },
    { exec: 'select name from emp where salary > ?;', params: [] },
    { exec: 'select name from emp; select dept from dept;' },
  ],
});
programs.push({
  name: 'BigInt integers',
  options: { integers: 'bigint' },
  steps: [
    { exec: 'create table t (a int, s text);' },
    { tables: { t: [{ a: big('9007199254740993'), s: 'big' }, { a: big(3), s: 'small' }, { a: null, s: 'none' }] } },
    { exec: 'select a, s from t where a > ?;', params: [big(4)] },
    { exec: 'select sum(a) as total, max(a) as top from t;' },
    { exec: 'select a + 1 as b from t;' },
  ],
});

// Node.js's outcomes, then a look that the programs do run queries.
const nodeOut = JSON.parse(runPrograms(DBCert, JSON.stringify(programs)));
const rowsSeen = nodeOut.flatMap(p => p.out).filter(o => Array.isArray(o) && o.length > 0).length;
const errorsSeen = nodeOut.flatMap(p => p.out).filter(o => o?.thrown !== undefined).length;

// The precompiled query, for the page under the policy.
const preDb = new DBCert();
preDb.exec('create table t (a int, s text);');
preDb.tables.t = [{ a: 1, s: 'one' }, { a: 2, s: 'two' }, { a: null, s: 'none' }];
const preSql = "select s, a * 10 as b from t where a > 1 or s = 'none';";
const preRows = preDb.exec(preSql);

// The pages.  Inline scripts are kept out of the page under the policy,
// which forbids them too.
const pages = {
  '/page.html': '<!doctype html><meta charset="utf-8">\n' +
    '<script src="/dbcert.js"></script>\n' +
    '<script type="module">\n' +
    "  import { DBCert, SQLError } from '/lib/index.mjs';\n" +
    '  window.lib = { DBCert, SQLError };\n' +
    '</script>\n',
  '/bare.html': '<!doctype html><meta charset="utf-8">\n' +
    '<script type="module">\n' +
    "  import { DBCert } from '/lib/index.mjs';\n" +
    '  try { new DBCert(); window.outcome = "no error"; } catch (e) { window.outcome = e.message; }\n' +
    '</script>\n',
  '/csp/page.html': '<!doctype html><meta charset="utf-8">\n' +
    '<script src="/dbcert.js"></script>\n' +
    '<script type="module" src="/csp/main.mjs"></script>\n',
  '/csp/main.mjs':
    "import { DBCert } from '/lib/index.mjs';\n" +
    'const outcome = {};\n' +
    'const db = new DBCert();\n' +
    "db.exec('create table t (a int, s text);');\n" +
    'db.tables.t = ' + JSON.stringify(preDb.tables.t) + ';\n' +
    'try { db.exec(' + JSON.stringify(preSql) + '); outcome.exec = "no error"; }\n' +
    'catch (e) { outcome.exec = e.name; }\n' +
    "try { outcome.rows = db.load(await import('/csp/query.mjs'))(); }\n" +
    'catch (e) { outcome.rows = e.name + ": " + e.message; }\n' +
    'window.outcome = outcome;\n',
  '/csp/query.mjs': preDb.precompile(preSql),
};

// Served from src/: these files, and the pages above.
const served = new Set(['/dbcert.js', '/lib/index.mjs', '/runtime/loader.mjs',
                        '/demo/index.html', '/demo/demo.mjs']);
const types = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript' };
const server = http.createServer((req, res) => {
  const p = new URL(req.url, 'http://localhost').pathname;
  const body = pages[p] ?? (served.has(p) ? fs.readFileSync(path.join(src, p)) : undefined);
  if (body === undefined) { res.writeHead(404); res.end(); return; }
  const headers = { 'Content-Type': types[path.extname(p)] + '; charset=utf-8' };
  if (p.startsWith('/csp/')) headers['Content-Security-Policy'] = "script-src 'self'";
  res.writeHead(200, headers);
  res.end(body);
});
await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
const base = 'http://127.0.0.1:' + server.address().port;

const browser = await chromium.launch();
try {
  console.log('Chromium ' + browser.version());

  /* A new page at path; errors it throws fail the check that opened it. */
  async function open(p) {
    const page = await browser.newPage();
    const errors = [];
    page.on('pageerror', e => errors.push(e));
    await page.goto(base + p);
    return { page, errors };
  }

  await check('dbcert.js defines the global dbcert, and no other', async () => {
    const { page, errors } = await open('/page.html');
    await page.waitForFunction(() => window.lib !== undefined);
    const g = await page.evaluate(() => ({
      dbcert: typeof dbcert, compileSQL: typeof compileSQL, runtime: typeof runtime,
      members: Object.keys(dbcert).sort(),
    }));
    assert.deepStrictEqual(g, {
      dbcert: 'object', compileSQL: 'undefined', runtime: 'undefined',
      members: ['compile', 'compileSQL', 'declare', 'parse', 'prepare', 'runtime', 'setOptim'],
    });
    assert.deepStrictEqual(errors, []);
    await page.close();
  });

  await check('without dbcert.js, new DBCert() says the compiler is missing', async () => {
    const { page, errors } = await open('/bare.html');
    await page.waitForFunction(() => window.outcome !== undefined);
    assert.strictEqual(await page.evaluate(() => window.outcome),
                       'dbcert: no compiler; load dbcert.js first, or pass options.compiler');
    assert.deepStrictEqual(errors, []);
    await page.close();
  });

  await check('the corpus and the library calls give what they give under Node.js', async () => {
    const { page, errors } = await open('/page.html');
    await page.waitForFunction(() => window.lib !== undefined);
    const out = JSON.parse(await page.evaluate(
      ([fn, json]) => new Function('return ' + fn)()(window.lib.DBCert, json),
      [runPrograms.toString(), JSON.stringify(programs)]));
    assert.strictEqual(out.length, nodeOut.length);
    out.forEach((p, i) => assert.deepStrictEqual(p, nodeOut[i], p.name));
    assert.deepStrictEqual(errors, []);
    console.log('     ' + programs.length + ' programs, ' +
                programs.reduce((n, p) => n + p.steps.length, 0) + ' steps: ' +
                rowsSeen + ' gave rows, ' + errorsSeen + ' threw');
    assert.ok(rowsSeen >= 20 && errorsSeen >= 10);
    await page.close();
  });

  await check('under script-src \'self\': exec fails with an EvalError, and a precompiled query runs', async () => {
    const { page, errors } = await open('/csp/page.html');
    await page.waitForFunction(() => window.outcome !== undefined);
    const outcome = await page.evaluate(() => window.outcome);
    assert.strictEqual(outcome.exec, 'EvalError');
    assert.deepStrictEqual(outcome.rows, preRows);
    assert.ok(preRows.length === 2);
    assert.deepStrictEqual(errors, []);
    await page.close();
  });

  await check('the demo page shows, for each example, what run gives under Node.js', async () => {
    const demo = await import(path.join(src, 'demo', 'demo.mjs'));
    const compiler = createRequire(import.meta.url)(path.join(src, 'dbcert.js'));
    const text = v => v === null || v === undefined ? 'NULL' : String(v);
    const shown = rows => {
      const columns = [...new Set(rows.flatMap(r => Object.keys(r)))];
      return [columns, ...rows.map(r => columns.map(c => text(r[c])))];
    };
    const { page, errors } = await open('/demo/index.html');
    await page.waitForSelector('#result > *');
    for (let i = 0; i < demo.examples.length; i++) {
      await page.selectOption('#example', { index: i });
      const got = await page.evaluate(() => ({
        error: document.querySelector('#result .error')?.textContent,
        tables: [...document.querySelectorAll('#result table')].map(t =>
          [...t.rows].map(r => [...r.cells].map(c => c.textContent))),
        code: document.getElementById('code').textContent,
      }));
      const want = demo.run(DBCert, compiler, demo.schema, JSON.stringify(demo.data), demo.examples[i][1]);
      const label = demo.examples[i][0];
      if (want.error !== undefined) {
        assert.strictEqual(got.error, want.error, label);
        continue;
      }
      assert.strictEqual(got.error, undefined, label);
      const tables = want.rows !== undefined
        ? (want.rows.length > 0 ? [shown(want.rows)] : [])
        : Object.values(want.tables).map(shown);
      assert.deepStrictEqual(got.tables, tables, label);
      if (want.code !== undefined) assert.strictEqual(got.code, want.code, label);
    }
    const kinds = demo.examples.map(([, q]) => {
      const r = demo.run(DBCert, compiler, demo.schema, JSON.stringify(demo.data), q);
      return r.error !== undefined ? 'error' : r.rows !== undefined ? 'rows' : 'changed';
    });
    console.log('     ' + demo.examples.length + ' examples: ' +
                ['rows', 'changed', 'error'].map(k => kinds.filter(x => x === k).length + ' ' + k).join(', '));
    assert.ok(['rows', 'changed', 'error'].every(k => kinds.includes(k)));
    assert.deepStrictEqual(errors, []);
    await page.close();
  });
} finally {
  await browser.close();
  server.close();
}

console.log('\n' + checks + ' checks, ' + failures + ' failures');
if (failures > 0) process.exit(1);

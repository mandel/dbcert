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

// The npm package, as a user gets it (Phase 6, DECISIONS D55).  Run from
// the src/ directory, after make js lib, with TypeScript's tsc:
//   node tests/test_package.mjs [tsc]
//
// It packs the repository with npm pack, installs the tarball in an
// empty project in a temporary directory, and checks, from there:
//
// - the tarball holds exactly the files package.json lists, and the ones
//   npm always adds;
// - `import { DBCert } from 'dbcert'` and `require('dbcert')` both work,
//   and give the same class: there is one implementation, an ES module,
//   which Node.js's require loads (no dual-package hazard);
// - `dbcert/compiler` is dbcert.js, which new DBCert({ compiler }) takes;
// - the package's other files cannot be imported by path;
// - none of this writes anything to stderr (no warning);
// - a TypeScript project, as an ES module and as CommonJS, type-checks
//   against the package's declarations, and they are not `any`: wrong
//   calls are errors.

import assert from 'node:assert';
import { execFileSync, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import url from 'node:url';

const src = path.join(path.dirname(url.fileURLToPath(import.meta.url)), '..');
const root = path.join(src, '..');
const tsc = process.argv[2] || 'tsc';

let checks = 0;
let failures = 0;
function check(name, f) {
  try {
    f();
    checks++;
    console.log('ok   ' + name);
  } catch (e) {
    failures++;
    console.log('FAIL ' + name + '\n     ' + String(e.stack || e).split('\n').slice(0, 8).join('\n     '));
  }
}

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'dbcert-package-'));
const project = path.join(tmp, 'project');
fs.mkdirSync(project);

/* Runs `node file` in the project; its stdout, and an error if it fails
 * or writes to stderr. */
function node(file) {
  const r = spawnSync(process.execPath, [file], { cwd: project, encoding: 'utf8' });
  if (r.status !== 0 || r.stderr !== '') {
    throw new Error(file + ' exited with ' + r.status + '\n' + r.stderr + r.stdout);
  }
  return r.stdout;
}

let tarball;
try {
  // Without its prepack script (make -C src js lib), whose output would
  // mix with npm's JSON: the Makefile runs this after building them.
  const [packed] = JSON.parse(execFileSync('npm', ['pack', '--json', '--ignore-scripts', '--pack-destination', tmp],
    { cwd: root, encoding: 'utf8', stdio: ['ignore', 'pipe', 'inherit'] }));
  tarball = path.join(tmp, packed.filename);

  check('the tarball holds the files package.json lists, and no other', () => {
    const files = packed.files.map(f => f.path).sort();
    assert.deepStrictEqual(files, [
      'DATA-MODEL.md', 'LICENSE', 'README.md', 'package.json',
      'src/dbcert.d.ts', 'src/dbcert.js',
      'src/lib/index.d.mts', 'src/lib/index.mjs',
      'src/runtime/loader.d.mts', 'src/runtime/loader.mjs',
    ]);
  });

  fs.writeFileSync(path.join(project, 'package.json'),
    JSON.stringify({ name: 'project', private: true }, null, 2));
  execFileSync('npm', ['install', '--no-audit', '--no-fund', '--ignore-scripts', tarball],
    { cwd: project, stdio: ['ignore', 'ignore', 'inherit'] });

  // The README's example, from an ES module and from CommonJS.
  const example = `
    const db = new DBCert();
    db.exec('create table emp (name text, age int, boss bool);');
    db.tables.emp = [ { name: 'Ann', age: 41, boss: true },
                      { name: 'Bob', age: 32, boss: false },
                      { name: null,  age: 25 } ];
    const out = [];
    out.push(db.exec('select name from emp where age > ?;', [30]));
    out.push(db.exec('select name, age from ? where age < ?;', [[{ name: 'Cy', age: 19 }], 30]));
    out.push(db.compile('select boss, count(*) as n from emp group by boss;')());
    try { db.exec('SELECT 1;'); } catch (e) { out.push(e instanceof SQLError && e.name); }
    console.log(JSON.stringify(out));
  `;
  const expected = JSON.stringify([
    [{ name: 'Ann' }, { name: 'Bob' }],
    [{ name: 'Cy', age: 19 }],
    [{ boss: true, n: 1 }, { boss: false, n: 1 }, { boss: null, n: 1 }],
    'SQLError',
  ]) + '\n';

  check("import { DBCert } from 'dbcert'", () => {
    fs.writeFileSync(path.join(project, 'esm.mjs'),
      "import { DBCert, SQLError } from 'dbcert';\n" + example);
    assert.strictEqual(node('esm.mjs'), expected);
  });

  check("require('dbcert')", () => {
    fs.writeFileSync(path.join(project, 'cjs.cjs'),
      "const { DBCert, SQLError } = require('dbcert');\n" + example);
    assert.strictEqual(node('cjs.cjs'), expected);
  });

  check('require and import give the same module, so the same classes', () => {
    fs.writeFileSync(path.join(project, 'same.cjs'), `
      const required = require('dbcert');
      import('dbcert').then(imported => {
        console.log(required.DBCert === imported.DBCert && required.SQLError === imported.SQLError);
      });
    `);
    assert.strictEqual(node('same.cjs'), 'true\n');
  });

  check("dbcert/compiler is dbcert.js, and new DBCert({ compiler }) takes it", () => {
    fs.writeFileSync(path.join(project, 'compiler.mjs'), `
      import { DBCert } from 'dbcert';
      import compiler from 'dbcert/compiler';
      const c = compiler.compile('create table t (a int); select a from t;');
      const db = new DBCert({ compiler });
      db.exec('create table t (a int);');
      db.tables.t = [{ a: 1 }, { a: 2 }];
      console.log(JSON.stringify([c.ok.columns, db.exec('select a from t where a > 1;')]));
    `);
    assert.strictEqual(node('compiler.mjs'),
      JSON.stringify([[{ name: 'a', key: '_c0_a', type: 'int' }], [{ a: 2 }]]) + '\n');
  });

  check("the package's other files are not exported", () => {
    fs.writeFileSync(path.join(project, 'private.mjs'), `
      for (const p of ['dbcert/src/lib/index.mjs', 'dbcert/src/runtime/loader.mjs']) {
        try { await import(p); console.log('imported ' + p); }
        catch (e) { console.log(e.code); }
      }
    `);
    assert.strictEqual(node('private.mjs'),
      'ERR_PACKAGE_PATH_NOT_EXPORTED\nERR_PACKAGE_PATH_NOT_EXPORTED\n');
  });

  check('a TypeScript project type-checks against the package, as ESM and as CommonJS', () => {
    fs.writeFileSync(path.join(project, 'tsconfig.json'), JSON.stringify({
      compilerOptions: {
        target: 'es2022', lib: ['es2022'], module: 'nodenext', moduleResolution: 'nodenext',
        strict: true, noEmit: true, types: [],
      },
      files: ['esm.mts', 'cjs.cts'],
    }, null, 2));
    const uses = `
      const db = new DBCert({ integers: 'bigint' });
      db.exec('create table t (a int);');
      db.tables.t = [{ a: 1n }];
      const rows: Row[] | number = db.exec('select a from t where a > ?;', [0]);
      const q: Statement = db.compile('select a from t;');
      const e: SQLError | undefined = undefined;
      // @ts-expect-error: exec takes SQL text
      db.exec(1);
      // @ts-expect-error: integers is 'number' or 'bigint'
      new DBCert({ integers: 'float' });
      // @ts-expect-error: a value is a number, bigint, string, boolean or null
      db.tables.t = [{ a: {} }];
      void rows; void q; void e;
    `;
    fs.writeFileSync(path.join(project, 'esm.mts'), `
      import { DBCert, SQLError, type Row, type Statement } from 'dbcert';
      import compiler from 'dbcert/compiler';
      const r = compiler.compile('select 1;');
      if (r.ok !== undefined) { const code: string = r.ok.code; void code; }
      new DBCert({ compiler });
    ` + uses);
    fs.writeFileSync(path.join(project, 'cjs.cts'), `
      import { DBCert, SQLError, type Row, type Statement } from 'dbcert';
    ` + uses);
    const r = spawnSync(tsc, ['-p', project], { encoding: 'utf8' });
    assert.strictEqual(r.status, 0, r.stdout + r.stderr);
  });
} finally {
  fs.rmSync(tmp, { recursive: true, force: true });
}

console.log('\n' + checks + ' checks, ' + failures + ' failures');
process.exit(failures === 0 ? 0 : 1);

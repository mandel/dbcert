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

/* The browser demo (Phase 6): CREATE TABLE statements, tables as JSON
 * and SQL in, a result table out.  `run` does the work and touches no
 * page, so that tests/test_browser.mjs can check the page against it
 * under Node.js; the rest wires it to index.html. */

/** The tables, in the `create table` statements' schema. */
export const schema = `create table employees (name text, dept text, salary int, bonus int);
create table depts (id text, floor int);`;

export const data = {
  employees: [
    { name: 'Ann', dept: 'eng', salary: 120, bonus: 10 },
    { name: 'Bob', dept: 'eng', salary: 95, bonus: null },
    { name: 'Cy', dept: 'ops', salary: 70, bonus: 5 },
    { name: 'Di', dept: 'ops', salary: 85 },
    { name: 'Ed', dept: 'sales', salary: 60, bonus: 20 },
  ],
  depts: [
    { id: 'eng', floor: 3 },
    { id: 'ops', floor: 1 },
    { id: 'hr', floor: 2 },
  ],
};

/** Example queries: a label, and SQL. */
export const examples = [
  ['Group by', 'select dept, count(*) as n, sum(salary) as total\nfrom employees\ngroup by dept;'],
  ['Join', 'select e.name, d.floor\nfrom employees e, depts d\nwhere e.dept = d.id and d.floor > 1;'],
  ['Subquery', 'select id from depts\nwhere not exists (select name from employees where dept = id);'],
  ['NULL', '-- bonus > 0 is unknown, not false, when bonus is NULL\nselect name, salary + bonus as pay\nfrom employees\nwhere bonus > 0;'],
  ['Insert', "insert into depts values ('sales', 4);"],
  ['Update, then a query', "update employees set salary = salary + 10 where dept = 'ops';\nselect name, salary from employees where dept = 'ops';"],
  ['Unsupported', "select name from employees where name like 'A%';"],
];

/**
 * Runs `query` on a new database: `schema` declares the tables, `json`
 * holds their rows.  Returns the query's rows or the number of rows its
 * statements changed, the tables after it, and, for a query alone, the
 * JavaScript the verified compiler produced; or the error, by stage.
 */
export function run(DBCert, compiler, schema, json, query) {
  const db = new DBCert({ compiler });
  try {
    db.exec(schema);
  } catch (e) {
    return { error: 'Schema: ' + e.message };
  }
  let tables;
  try {
    tables = JSON.parse(json);
  } catch (e) {
    return { error: 'Tables: ' + e.message };
  }
  if (tables === null || typeof tables !== 'object' || Array.isArray(tables)) {
    return { error: 'Tables: an object, with an array of rows for each table' };
  }
  for (const [t, rows] of Object.entries(tables)) db.tables[t] = rows;
  let result;
  try {
    result = db.exec(query);
  } catch (e) {
    return { error: e.name + ': ' + e.message };
  }
  const compiled = compiler.compile(schema + '\n' + query);
  return {
    rows: Array.isArray(result) ? result : undefined,
    changed: typeof result === 'number' ? result : undefined,
    tables: Object.fromEntries(Object.entries(db.tables)),
    code: compiled.ok === undefined ? undefined : compiled.ok.code,
  };
}

/* The page. */

function cell(v) {
  const td = document.createElement('td');
  if (v === null || v === undefined) {
    td.textContent = 'NULL';
    td.className = 'null';
  } else {
    td.textContent = String(v);
    if (typeof v === 'number' || typeof v === 'bigint') td.className = 'num';
  }
  return td;
}

function table(rows) {
  const t = document.createElement('table');
  const columns = [...new Set(rows.flatMap(r => Object.keys(r)))];
  const head = t.createTHead().insertRow();
  for (const c of columns) {
    const th = document.createElement('th');
    th.textContent = c;
    const values = rows.map(r => r[c]).filter(v => v !== null && v !== undefined);
    if (values.length > 0 && values.every(v => typeof v === 'number' || typeof v === 'bigint')) {
      th.className = 'num';
    }
    head.appendChild(th);
  }
  const body = t.createTBody();
  for (const r of rows) {
    const tr = body.insertRow();
    for (const c of columns) tr.appendChild(cell(r[c]));
  }
  return t;
}

function caption(text) {
  const p = document.createElement('p');
  p.className = 'caption';
  p.textContent = text;
  return p;
}

export function start(DBCert, compiler) {
  const $ = id => document.getElementById(id);
  $('schema').value = schema;
  $('tables').value = JSON.stringify(data, null, 2).replace(/\{\n\s+("[^{}]*?)\n\s+\}/g,
    (_, inner) => '{ ' + inner.replace(/\n\s+/g, ' ') + ' }');
  const picker = $('example');
  for (const [label, sql] of examples) {
    const o = document.createElement('option');
    o.textContent = label;
    o.value = sql;
    picker.appendChild(o);
  }
  $('query').value = examples[0][1];
  picker.addEventListener('change', () => { $('query').value = picker.value; go(); });

  function go() {
    const out = $('result');
    out.replaceChildren();
    const r = run(DBCert, compiler, $('schema').value, $('tables').value, $('query').value);
    $('code').textContent = r.code ?? '(This shows the code of a query alone, without INSERT, UPDATE or DELETE.)';
    if (r.error !== undefined) {
      const p = caption(r.error);
      p.className = 'error';
      p.setAttribute('role', 'alert');
      out.appendChild(p);
      return;
    }
    if (r.rows !== undefined) {
      out.appendChild(caption(r.rows.length + (r.rows.length === 1 ? ' row' : ' rows')));
      if (r.rows.length > 0) out.appendChild(table(r.rows));
    } else {
      out.appendChild(caption(r.changed + (r.changed === 1 ? ' row' : ' rows') + ' changed. The tables after:'));
      for (const [t, rows] of Object.entries(r.tables)) {
        out.appendChild(caption(t));
        out.appendChild(table(rows));
      }
    }
  }
  $('run').addEventListener('click', go);
  for (const id of ['schema', 'tables', 'query']) {
    $(id).addEventListener('keydown', e => {
      if (e.key === 'Enter' && (e.ctrlKey || e.metaKey)) { e.preventDefault(); go(); }
    });
  }
  go();
}

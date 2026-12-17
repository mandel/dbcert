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

/**
 * DBCert as a library: an in-memory database queried with SQL that the
 * verified compiler turns into JavaScript.
 *
 * ```
 * const db = new DBCert();
 * db.exec('create table t (a int, s text);');
 * db.tables.t = [{ a: 1, s: 'x' }, { a: 2, s: null }];
 * db.exec('select s from t where a = ?;', [1]);   // [{ s: 'x' }]
 * db.exec('select b from ? where b > 1;', [[{ b: 1 }, { b: 2 }]]);  // [{ b: 2 }]
 * db.exec('update t set a = a + 1 where s = ?;', ['x']);  // 1, the rows changed
 * ```
 *
 * Everything here is unverified glue around the compiler (DECISIONS
 * D43): it keeps the schema, checks rows against it, converts them to
 * and from the encoding the compiled code uses, and applies what INSERT,
 * UPDATE and DELETE do.  SQL text is read only by dbcert.js: `parse`
 * describes its statements and placeholders, and `prepare` binds the
 * parameters of one statement and compiles its query with the verified
 * compiler (D47).  INSERT, UPDATE and DELETE are unverified (D46): the
 * rows they change come from a compiled query, but this module changes
 * `tables`.
 *
 * No I/O and no Node.js API: the same module runs in a browser, given
 * the compiler (a `<script src="dbcert.js">` defines it as the global
 * `dbcert`).
 */

import { loadQuery, moduleSource, type Query } from '../runtime/loader.mjs';

/** A value in a row: `number` or `bigint` for `int`, `string` for
 *  `text`, `boolean` for `bool`, and `null` (or a missing property) for
 *  SQL NULL. */
export type Value = number | bigint | string | boolean | null;

/** A row: one property per column. */
export type Row = { [column: string]: Value };

export type ColumnType = 'int' | 'text' | 'bool';

/** A column of a table, as its CREATE TABLE declares it. */
export interface ColumnDeclaration { name: string; type: ColumnType }

/** A column of a query's result, as the compiler reports it: `name` is
 *  what the query calls it, `key` the property that holds it in the rows
 *  the compiled code returns. */
export interface Column { name: string; key: string; type: ColumnType }

export type Schema = { [table: string]: ColumnDeclaration[] };

type Result<T> = { ok: T; error?: undefined } | { ok?: undefined; error: string };

/** A query compiled by the verified compiler. */
export interface Compiled { code: string; columns: Column[]; tables: Schema }

/** A statement of SQL text, as `parse` describes it. */
export type Described =
  | { kind: 'create'; table: string; columns: ColumnDeclaration[] }
  | { kind: 'query' }
  | { kind: 'insert' | 'update' | 'delete'; table: string };

/** A `?` of SQL text, and whether it is in the place of a table. */
export interface Placeholder { table: boolean; line: number; column: number }

/** A parameter as `prepare` takes it: an integer as its decimal digits. */
export type Tagged =
  | null | { int: string } | { text: string } | { bool: boolean } | { table: ColumnDeclaration[] };

/** A statement, ready to run, as `prepare` returns it.  `paramTables`
 *  names the table each table parameter is declared as, by the index of
 *  its `?`. */
export type Prepared = (
  | { kind: 'query'; query: Compiled }
  | { kind: 'rows'; table: string; rows: (number | string | boolean | null)[][] }
  | { kind: 'insert'; table: string; targets: string[]; query: Compiled }
  | { kind: 'update' | 'delete'; table: string; place: string;
      fixed: [string, number | string | boolean | null][]; computed: [string, string][];
      query: Compiled | null }
) & { paramTables: { [index: string]: string } };

/** What dbcert.js exports (src/extraction/dbcertJS.ml) that the library
 *  uses. */
export interface Compiler {
  parse(sql: string): Result<{ statements: Described[]; params: Placeholder[] }>;
  prepare(sql: string, index: number, schema: Schema, params: Tagged[]): Result<Prepared>;
  runtime: string;
}

export interface Options {
  /** The compiler, dbcert.js.  By default, the global `dbcert` if there
   *  is one (a browser that loaded dbcert.js), else, under Node.js,
   *  `../dbcert.js` next to this module. */
  compiler?: Compiler;
  /** How `int` values come back, from queries and in the rows INSERT and
   *  UPDATE write: as `number` (the default), which is a `RangeError`
   *  beyond ±(2^53 − 1) for a query, or as `bigint`. */
  integers?: 'number' | 'bigint';
}

/** A parameter: a value, or, for a `?` in the place of a table (`from
 *  ?`), its rows. */
export type Parameter = Value | Row[];

/** A query run with its parameters, if it has any. */
export type Statement = (params?: Parameter[]) => Row[];

/** What a precompiled module (see `DBCert.precompile`) exports. */
export interface PrecompiledModule {
  query: Query;
  columns: Column[];
  tables: Schema;
}

/** SQL dbcert does not accept, with an explanation: a syntax error, or
 *  a construct it does not support, named. */
export class SQLError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'SQLError';
  }
}

// import.meta.url, which both Node.js and browsers define; declared here
// so that the library needs neither the DOM's types nor Node.js's.
declare global {
  interface ImportMeta { readonly url: string }
}

function defaultCompiler(): Compiler {
  const g = globalThis as { dbcert?: Compiler; process?: { getBuiltinModule?: (m: string) => unknown } };
  if (g.dbcert !== undefined) return g.dbcert;
  const nodeModule = g.process?.getBuiltinModule?.('node:module') as
    { createRequire(url: string): (id: string) => unknown } | undefined;
  if (nodeModule !== undefined) {
    return nodeModule.createRequire(import.meta.url)('../dbcert.js') as Compiler;
  }
  throw new Error('dbcert: no compiler; load dbcert.js first, or pass options.compiler');
}

const hasOwn = (o: object, k: string) => Object.prototype.hasOwnProperty.call(o, k);

function ok<T>(r: Result<T>): T {
  if (r.error !== undefined) throw new SQLError(r.error);
  return r.ok;
}

/* The verified encoding of a NULL of each type: `dright` of the type's
 * default (value_to_data in SQLToNRACert's jsql/data/TnullTD.v, with
 * Tuple.default_value): 0, "" and true.  Integers are BigInts in the
 * compiled code. */
const nullOf: { [t in ColumnType]: { $right: bigint | string | boolean } } = {
  int: { $right: 0n },
  text: { $right: '' },
  bool: { $right: true },
};

function describe(v: unknown): string {
  if (typeof v === 'string') return JSON.stringify(v);
  if (typeof v === 'bigint') return v + 'n';
  if (v !== null && typeof v === 'object') return Array.isArray(v) ? 'an array' : 'an object';
  return String(v);
}

/* One value of a row, checked against its column's type and encoded. */
function encodeValue(v: unknown, type: ColumnType, where: () => string): unknown {
  if (v === null || v === undefined) return nullOf[type];
  switch (type) {
    case 'int':
      if (typeof v === 'bigint') return { $left: v };
      if (typeof v === 'number' && Number.isSafeInteger(v)) return { $left: BigInt(v) };
      if (typeof v === 'number' && Number.isInteger(v)) {
        throw new RangeError('dbcert: ' + where() + ': ' + v +
                             ' is beyond ±(2^53 − 1); pass it as a bigint');
      }
      break;
    case 'text':
      if (typeof v === 'string') return { $left: v };
      break;
    case 'bool':
      if (typeof v === 'boolean') return { $left: v };
      break;
  }
  throw new TypeError('dbcert: ' + where() + ' is ' + type + ', not ' + describe(v));
}

/* One table, checked against its declaration, in the encoding the
 * compiled code reads: { $coll: [ { "t.a": { $left: v } | NULL } ], $length }. */
function encodeTable(name: string, columns: ColumnDeclaration[], rows: unknown): unknown {
  const declared = new Set(columns.map(c => c.name));
  const coll = arrayOfRows(name, rows).map((row: object, i: number) => {
    for (const k of Object.keys(row)) {
      if (!declared.has(k)) {
        throw new TypeError('dbcert: row ' + i + ' of ' + name + ' has a column ' +
                            JSON.stringify(k) + ' that the table does not declare');
      }
    }
    const encoded: { [key: string]: unknown } = {};
    for (const c of columns) {
      const v = (row as { [k: string]: unknown })[c.name];
      encoded[name + '.' + c.name] =
        encodeValue(v, c.type, () => 'column ' + c.name + ' of row ' + i + ' of ' + name);
    }
    return encoded;
  });
  return { $coll: coll, $length: coll.length };
}

/* The rows of table `name`, checked to be an array of objects. */
function arrayOfRows(name: string, rows: unknown): object[] {
  if (!Array.isArray(rows)) {
    throw new TypeError('dbcert: tables.' + name + ' must be an array of rows, not ' + describe(rows));
  }
  rows.forEach((row: unknown, i: number) => {
    if (row === null || typeof row !== 'object' || Array.isArray(row)) {
      throw new TypeError('dbcert: row ' + i + ' of ' + name + ' must be an object, not ' + describe(row));
    }
  });
  return rows as object[];
}

/* Whether a string is Unicode text: no lone surrogate.  One that is not
 * has no UTF-8 form, so it cannot reach dbcert.js unchanged (D49). */
const wellFormed = (s: string) => !/\p{Cs}/u.test(s);
const lone = 'it has a lone surrogate';

function checkSQL(sql: unknown): asserts sql is string {
  if (typeof sql !== 'string') throw new TypeError('dbcert: the SQL must be a string');
  if (!wellFormed(sql)) throw new TypeError('dbcert: the SQL is not well-formed Unicode: ' + lone);
}

/* A value parameter, for `prepare`.  dbcert.js reads an integer into an
 * OCaml int, which has 32 bits there (DECISIONS D35). */
function tagValue(v: unknown, i: number): Tagged {
  const param = 'parameter ' + (i + 1);
  if (v === null || v === undefined) return null;
  if (Array.isArray(v)) {
    throw new TypeError('dbcert: ' + param + ' is an array, but its ? is not in the place of ' +
                        'a table, as in from ?');
  }
  if (typeof v === 'boolean') return { bool: v };
  if (typeof v === 'string') {
    if (!wellFormed(v)) throw new TypeError('dbcert: ' + param + ' is not well-formed Unicode: ' + lone);
    return { text: v };
  }
  if (typeof v === 'number' || typeof v === 'bigint') {
    if (typeof v === 'number' && !Number.isSafeInteger(v)) {
      throw new TypeError('dbcert: ' + param + ' is ' + v +
                          '; an int parameter must be an integer within ±(2^53 − 1)');
    }
    const n = BigInt(v);
    if (n > 2147483647n || n < -2147483647n) {
      throw new RangeError('dbcert: ' + param + ' is ' + n +
                           '; integer literals, and so int parameters, must be within ±2147483647');
    }
    return { int: String(n) };
  }
  throw new TypeError('dbcert: ' + param + ' is ' + describe(v) +
                      '; it must be a number, a bigint, a string, a boolean or null');
}

/* The type of a value of a table parameter. */
function typeOf(v: unknown, where: () => string): ColumnType {
  if (typeof v === 'bigint' || (typeof v === 'number' && Number.isInteger(v))) return 'int';
  if (typeof v === 'string') return 'text';
  if (typeof v === 'boolean') return 'bool';
  throw new TypeError('dbcert: ' + where() + ' is ' + describe(v) +
                      '; a value must be an integer, a string, a boolean or null');
}

/* The columns of a table given as a parameter, from its rows: every
 * property some row has, typed by its non-null values.  dbcert.js checks
 * that SQL can name them. */
function inferColumns(rows: unknown[], i: number): ColumnDeclaration[] {
  const param = 'parameter ' + (i + 1);
  if (rows.length === 0) {
    throw new TypeError('dbcert: ' + param + ' is an empty array, so its columns cannot be ' +
                        'told; declare the table with create table and put the rows in db.tables');
  }
  const types = new Map<string, ColumnType | null>();
  rows.forEach((row: unknown, r: number) => {
    if (row === null || typeof row !== 'object' || Array.isArray(row)) {
      throw new TypeError('dbcert: row ' + r + ' of ' + param + ' must be an object, not ' + describe(row));
    }
    for (const [k, v] of Object.entries(row)) {
      if (!types.has(k)) types.set(k, null);
      if (v === null || v === undefined) continue;
      const t = typeOf(v, () => 'column ' + k + ' of row ' + r + ' of ' + param);
      const before = types.get(k);
      if (before === null) types.set(k, t);
      else if (before !== t) {
        throw new TypeError('dbcert: column ' + k + ' of ' + param + ' holds both ' + before +
                            ' and ' + t + ' values');
      }
    }
  });
  return [...types].map(([name, type]) => {
    if (type === null) {
      throw new TypeError('dbcert: column ' + name + ' of ' + param + ' holds only nulls, so ' +
                          'its type cannot be told; declare the table with create table and ' +
                          'put the rows in db.tables');
    }
    return { name, type };
  });
}

/* The parameters of a text, for `prepare`, and the rows of its table
 * parameters, by index. */
interface Bound { tagged: Tagged[]; rows: Map<number, Row[]> }

function bind(at: Placeholder[], params: Parameter[] | undefined): Bound {
  if (!Array.isArray(params ?? [])) {
    throw new TypeError('dbcert: the parameters must be an array');
  }
  const given = params === undefined ? 0 : params.length;
  if (given !== at.length) {
    throw new TypeError('dbcert: the query has ' + at.length + ' parameter' +
                        (at.length === 1 ? '' : 's') + ', ' + given + ' given');
  }
  const bound: Bound = { tagged: [], rows: new Map() };
  at.forEach((p, i) => {
    const v = params![i];
    if (!p.table) {
      bound.tagged.push(tagValue(v, i));
    } else if (!Array.isArray(v)) {
      throw new TypeError('dbcert: parameter ' + (i + 1) + ' is in the place of a table, so it ' +
                          'must be an array of rows, not ' + describe(v));
    } else {
      bound.tagged.push({ table: inferColumns(v, i) });
      bound.rows.set(i, v);
    }
  });
  return bound;
}

/* A compiled query, loaded, and the result columns checked. */
interface Loaded { query: Query; columns: Column[]; tables: Schema }

/* A prepared statement with its queries loaded. */
type Ready = { plan: Prepared; query: Loaded | undefined };

export class DBCert {
  /** The rows of each table, by name: plain objects, one property per
   *  column.  A table's rows are checked against its declaration every
   *  time a query reads it. */
  tables: { [table: string]: Row[] } = {};

  readonly #compiler: Compiler;
  readonly #bigints: boolean;
  #schema: Schema = {};
  readonly #parsed = new Map<string, { statements: Described[]; params: Placeholder[] }>();
  readonly #prepared = new Map<string, Ready>();
  /* What exec has replaced in `tables`, to put back if it fails. */
  #saved: Map<string, { had: boolean; rows: Row[] }> | undefined;

  constructor(options: Options = {}) {
    this.#compiler = options.compiler ?? defaultCompiler();
    this.#bigints = options.integers === 'bigint';
  }

  /** The declared tables and their columns, in declaration order. */
  get schema(): Schema {
    return JSON.parse(JSON.stringify(this.#schema)) as Schema;
  }

  /**
   * Runs SQL text: `create table` statements, at most one query, and
   * `insert`, `update` and `delete` statements, in order, with `?`
   * placeholders for `params`: a value, or, in the place of a table
   * (`from ?`), an array of rows, whose columns are told from the rows.
   * Declared tables are added to the schema, and get an empty `tables`
   * entry if they have none.  Returns the query's rows; without a query,
   * the number of rows that `insert`, `update` and `delete` changed, if
   * there are any; else the number of tables declared.
   *
   * It runs all of the text or none of it: if a statement fails, the
   * schema and `tables` are as they were before.  `insert`, `update` and
   * `delete` are unverified (DECISIONS D46): they put new arrays in
   * `tables`, and new objects for the rows they change, and leave the
   * arrays and rows they replace as they were.  The rows they change, and
   * the values they compute, come from queries the verified compiler
   * compiles.
   */
  exec(sql: string, params?: Parameter[]): Row[] | number {
    checkSQL(sql);
    const { statements, params: at } = this.#parse(sql);
    const queries = statements.filter(s => s.kind === 'query').length;
    if (queries > 1) {
      throw new SQLError('exec runs at most one query; this text has ' + queries);
    }
    for (const s of statements) {
      if (s.kind === 'create' && hasOwn(this.#schema, s.table)) {
        throw new SQLError('table ' + s.table + ' is already declared');
      }
    }
    const bound = bind(at, params);
    return this.#atomically(() => {
      let rows: Row[] | undefined;
      let changed = 0;
      let creates = 0;
      let writes = 0;
      for (const [i, s] of statements.entries()) {
        if (s.kind === 'create') {
          creates++;
          this.#addTables({ [s.table]: s.columns });
          continue;
        }
        const ready = this.#prepare(sql, i, this.#schema, bound.tagged);
        if (ready.plan.kind === 'query') {
          rows = this.#objects(ready.query!, ready.plan.paramTables, bound.rows);
        } else {
          writes++;
          changed += this.#write(ready, bound.rows);
        }
      }
      return rows ?? (writes > 0 ? changed : creates);
    });
  }

  /**
   * Compiles one query, with no `create table`, against the current
   * schema, and returns a function that runs it on the current rows.  A
   * query with `?` placeholders is compiled again, once per distinct set
   * of parameters (they become literals); errors that do not depend on
   * them are reported here, by compiling it with NULLs in their place.
   * A query with a table parameter is only parsed here, since its
   * columns are known only from the rows it is given.
   */
  compile(sql: string): Statement {
    checkSQL(sql);
    const { params: at } = this.#onlyQuery(sql, 'compile');
    const schema = this.#schema;
    if (!at.some(p => p.table)) this.#prepare(sql, 0, schema, at.map(() => null));
    return (params?: Parameter[]) => {
      const bound = bind(at, params);
      const ready = this.#prepare(sql, 0, schema, bound.tagged);
      return this.#objects(ready.query!, ready.plan.paramTables, bound.rows);
    };
  }

  /**
   * The text of an ES module that runs `sql` without compiling anything
   * at run time: for pages whose Content-Security-Policy forbids
   * evaluating code (`new Function`).  Write it to a file ahead of time,
   * import it, and pass it to `load`.  The query takes no parameters.
   */
  precompile(sql: string): string {
    checkSQL(sql);
    const { params: at } = this.#onlyQuery(sql, 'precompile');
    if (at.length > 0) throw new SQLError('a precompiled query cannot take parameters');
    const plan = ok(this.#compiler.prepare(sql, 0, this.#schema, []));
    if (plan.kind !== 'query') throw new Error('dbcert: prepare did not give a query');
    const { code, columns, tables } = plan.query;
    checkNames(columns);
    return moduleSource(code, this.#compiler.runtime) +
      'export const columns = ' + JSON.stringify(columns) + ';\n' +
      'export const tables = ' + JSON.stringify(tables) + ';\n';
  }

  /** The statement for a module `precompile` wrote.  The tables it reads
   *  must be declared here with the same columns. */
  load(module: PrecompiledModule): Statement {
    for (const [t, cols] of Object.entries(module.tables)) {
      if (JSON.stringify(this.#schema[t]) !== JSON.stringify(cols)) {
        throw new SQLError('the precompiled query was compiled for a table ' + t +
                           ' of columns ' + JSON.stringify(cols) +
                           ', which this database does not declare');
      }
    }
    checkNames(module.columns);
    return (params?: Parameter[]) => {
      bind([], params);
      return this.#objects(module, {}, new Map());
    };
  }

  #parse(sql: string): { statements: Described[]; params: Placeholder[] } {
    let parsed = this.#parsed.get(sql);
    if (parsed === undefined) {
      parsed = ok(this.#compiler.parse(sql));
      remember(this.#parsed, sql, parsed);
    }
    return parsed;
  }

  /* The statements of a text that must be exactly one query. */
  #onlyQuery(sql: string, method: string): { params: Placeholder[] } {
    const { statements, params } = this.#parse(sql);
    if (statements.some(s => s.kind === 'insert' || s.kind === 'update' || s.kind === 'delete')) {
      throw new SQLError(method + ' takes a query; run INSERT, UPDATE and DELETE with exec');
    }
    if (statements.some(s => s.kind === 'create')) {
      throw new SQLError(method + ' takes a query only; declare tables with exec');
    }
    if (statements.length !== 1) {
      throw new SQLError(method + ' takes exactly one query; this text has ' + statements.length);
    }
    return { params };
  }

  /* Statement `i` of `sql`, prepared by dbcert.js against `schema`, with
   * its query loaded; cached. */
  #prepare(sql: string, i: number, schema: Schema, tagged: Tagged[]): Ready {
    const key = JSON.stringify([sql, i, schema, tagged]);
    let ready = this.#prepared.get(key);
    if (ready === undefined) {
      const plan = ok(this.#compiler.prepare(sql, i, schema, tagged));
      const compiled = plan.kind === 'rows' ? null : plan.query;
      if (plan.kind === 'query') checkNames(plan.query.columns);
      ready = {
        plan,
        query: compiled === null ? undefined : {
          query: loadQuery(compiled.code, this.#compiler.runtime),
          columns: compiled.columns,
          tables: compiled.tables,
        },
      };
      remember(this.#prepared, key, ready);
    }
    return ready;
  }

  #addTables(tables: Schema): void {
    for (const [t, cols] of Object.entries(tables)) {
      this.#schema[t] = cols;
      if (!hasOwn(this.tables, t)) this.#setRows(t, []);
    }
  }

  /* Runs `f`; if it throws, puts the schema and the tables back as they
   * were. */
  #atomically<T>(f: () => T): T {
    const schema = this.#schema;
    const saved = new Map<string, { had: boolean; rows: Row[] }>();
    this.#schema = { ...schema };
    this.#saved = saved;
    try {
      return f();
    } catch (e) {
      this.#schema = schema;
      for (const [t, { had, rows }] of saved) {
        if (had) this.tables[t] = rows;
        else delete this.tables[t];
      }
      throw e;
    } finally {
      this.#saved = undefined;
    }
  }

  #setRows(t: string, rows: Row[]): void {
    if (this.#saved !== undefined && !this.#saved.has(t)) {
      this.#saved.set(t, { had: hasOwn(this.tables, t), rows: this.tables[t] });
    }
    this.tables[t] = rows;
  }

  /* A value dbcert.js gives for column `c` of a table, as the library
   * gives values back. */
  #value(v: Value, c: ColumnDeclaration): Value {
    return typeof v === 'number' && c.type === 'int' && this.#bigints ? BigInt(v) : v;
  }

  /* Runs an INSERT, UPDATE or DELETE (unverified, DECISIONS D46) as
   * dbcert.js planned it; returns the number of rows it changed. */
  #write({ plan, query }: Ready, given: Map<number, Row[]>): number {
    if (plan.kind === 'query') throw new Error('dbcert: not a write');
    const t = plan.table;
    const columns = this.#schema[t];
    const rows = arrayOfRows(t, this.tables[t]) as Row[];
    const fresh = (values: Map<string, Value>): Row => {
      const r: Row = {};
      for (const c of columns) r[c.name] = values.has(c.name) ? this.#value(values.get(c.name)!, c) : null;
      return r;
    };

    if (plan.kind === 'rows') {
      const added = plan.rows.map(vs => fresh(new Map(columns.map((c, j) => [c.name, vs[j]]))));
      this.#setRows(t, [...rows, ...added]);
      return added.length;
    }

    if (plan.kind === 'insert') {
      const result = this.#values(query!, plan.paramTables, given);
      const added = result.map(vs => fresh(new Map(plan.targets.map((c, j) => [c, vs[j]]))));
      this.#setRows(t, [...rows, ...added]);
      return added.length;
    }

    // UPDATE and DELETE: the query, over the table with one more column,
    // the place of each row, gives the rows to change and their computed
    // values.  Without a query, every row changes.
    let chosen: Map<number, Value[]> | undefined;
    if (query !== undefined) {
      const numbered = rows.map((r, i): Row => {
        if (hasOwn(r, plan.place)) {
          throw new TypeError('dbcert: row ' + i + ' of ' + t + ' has a column ' +
                              JSON.stringify(plan.place) + ' that the table does not declare');
        }
        return { ...r, [plan.place]: i };
      });
      const at = query.columns.findIndex(c => c.name === plan.place);
      const result = this.#values(query, plan.paramTables, given, { [t]: numbered });
      chosen = new Map(result.map(vs => [Number(vs[at]), vs]));
    }
    const changes = (i: number) => chosen === undefined || chosen.has(i);
    const count = chosen === undefined ? rows.length : chosen.size;

    if (plan.kind === 'delete') {
      this.#setRows(t, rows.filter((_r, i) => !changes(i)));
      return count;
    }
    const column = (name: string) => columns.find(c => c.name === name)!;
    const computed = plan.computed.map(([c, key]) =>
      ({ c: column(c), at: query!.columns.findIndex(col => col.name === key) }));
    this.#setRows(t, rows.map((r, i) => {
      if (!changes(i)) return r;
      const changed: Row = { ...r };
      for (const [c, v] of plan.fixed) changed[c] = this.#value(v, column(c));
      for (const { c, at } of computed) changed[c.name] = chosen!.get(i)![at];
      return changed;
    }));
    return count;
  }

  /* Runs a compiled query and gives its rows as objects. */
  #objects(loaded: Loaded, paramTables: { [index: string]: string },
           given: Map<number, Row[]>): Row[] {
    return this.#values(loaded, paramTables, given).map(vs => {
      const out: Row = {};
      loaded.columns.forEach((c, j) => { out[c.name] = vs[j]; });
      return out;
    });
  }

  /* Runs a compiled query.  The database is a proxy that encodes, and
   * checks, a table only when the query reads it: the compiled code reads
   * a table t as recDot(constants0, "t"), an own-property lookup.  The
   * rows of the table parameters are in `given`, by the index of their
   * `?`, and `instead` replaces rows of `tables`.  Each result row is
   * given as its values, in the order of the result columns. */
  #values({ query, columns, tables }: Loaded, paramTables: { [index: string]: string },
          given: Map<number, Row[]>, instead: { [table: string]: Row[] } = {}): Value[][] {
    const rowsOf: { [table: string]: unknown } = { ...instead };
    for (const [i, name] of Object.entries(paramTables)) rowsOf[name] = given.get(Number(i));
    const encoded = new Map<string, unknown>();
    const read = (t: string): unknown => {
      if (!encoded.has(t)) {
        encoded.set(t, encodeTable(t, tables[t], hasOwn(rowsOf, t) ? rowsOf[t] : this.tables[t]));
      }
      return encoded.get(t);
    };
    const db = new Proxy({}, {
      getOwnPropertyDescriptor: (_target, t) =>
        typeof t === 'string' && hasOwn(tables, t)
          ? { value: read(t), writable: false, enumerable: true, configurable: true }
          : undefined,
      has: (_target, t) => typeof t === 'string' && hasOwn(tables, t),
      get: (_target, t) => typeof t === 'string' && hasOwn(tables, t) ? read(t) : undefined,
    });
    const result = query(db) as { $coll: { [key: string]: { $left?: unknown } }[] };
    return result.$coll.map(row => columns.map(c => {
      const cell = row[c.key];
      return hasOwn(cell, '$left') ? this.#decode(cell.$left, c) : null;
    }));
  }

  #decode(v: unknown, c: Column): Value {
    if (typeof v !== 'bigint') return v as Value;
    if (this.#bigints) return v;
    if (v > BigInt(Number.MAX_SAFE_INTEGER) || v < BigInt(Number.MIN_SAFE_INTEGER)) {
      throw new RangeError('dbcert: the result ' + v + ' in column ' + c.name +
                           " is beyond ±(2^53 − 1); use new DBCert({ integers: 'bigint' })");
    }
    return Number(v);
  }
}

/* A bounded cache: the oldest entry goes when it is full. */
function remember<V>(cache: Map<string, V>, key: string, value: V): void {
  if (cache.size >= 256) cache.delete(cache.keys().next().value!);
  cache.set(key, value);
}

/* Two result columns with the same name would overwrite each other in a
 * row. */
function checkNames(columns: Column[]): void {
  const seen = new Set<string>();
  for (const c of columns) {
    if (seen.has(c.name)) {
      throw new SQLError('the result has two columns named ' + c.name + '; rename one with as');
    }
    seen.add(c.name);
  }
}

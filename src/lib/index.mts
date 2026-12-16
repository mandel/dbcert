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
 * ```
 *
 * Everything here is unverified glue around the compiler (DECISIONS
 * D43): it keeps the schema, checks rows against it, converts them to
 * and from the encoding the compiled code uses, and substitutes
 * parameters.  The queries themselves are compiled by dbcert.js and run
 * as compiled.
 *
 * No I/O and no Node.js API: the same module runs in a browser, given
 * the compiler (a `<script src="dbcert.js">` defines it as the global
 * `dbcert`).
 */

import { loadQuery, moduleSource, type Query } from '../runtime/loader.mjs';
import { isName, placeholders } from './sql.mjs';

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

/** What dbcert.js exports (src/extraction/dbcertJS.ml). */
export interface Compiler {
  compile(sql: string): Result<{ code: string; columns: Column[]; tables: Schema }>;
  declare(sql: string): Result<{ tables: Schema; queries: number }>;
  runtime: string;
}

export interface Options {
  /** The compiler, dbcert.js.  By default, the global `dbcert` if there
   *  is one (a browser that loaded dbcert.js), else, under Node.js,
   *  `../dbcert.js` next to this module. */
  compiler?: Compiler;
  /** How `int` results come back: as `number` (the default), which is a
   *  `RangeError` beyond ±(2^53 − 1), or as `bigint`. */
  integers?: 'number' | 'bigint';
}

/** A parameter: a value, or, for a `?` in the place of a table (`from
 *  ?`), its rows. */
export type Parameter = Value | Row[];

/** A query run with its parameters, if it has any. */
export type Statement = (params?: Parameter[]) => Row[];

/** A query dbcert does not accept, with the compiler's explanation: a
 *  syntax error, or a construct it does not support, named. */
export class SQLError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'SQLError';
  }
}

/** What a precompiled module (see `DBCert.precompile`) exports. */
export interface PrecompiledModule {
  query: Query;
  columns: Column[];
  tables: Schema;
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
  if (!Array.isArray(rows)) {
    throw new TypeError('dbcert: tables.' + name + ' must be an array of rows, not ' + describe(rows));
  }
  const declared = new Set(columns.map(c => c.name));
  const coll = rows.map((row: unknown, i: number) => {
    if (row === null || typeof row !== 'object' || Array.isArray(row)) {
      throw new TypeError('dbcert: row ' + i + ' of ' + name + ' must be an object, not ' + describe(row));
    }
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

/* The SQL text that declares a schema, to put before a query. */
function schemaText(schema: Schema): string {
  return Object.entries(schema)
    .map(([t, cols]) => 'create table ' + t + ' (' +
         cols.map(c => c.name + ' ' + c.type).join(', ') + ');\n')
    .join('');
}

/* The SQL literal for a parameter.  Strings use the lexer's escapes:
 * \\, \', \n and \t (SQLToNRACert's sql_lexer.mll). */
function literal(v: unknown, i: number): string {
  if (v === null || v === undefined) return 'null';
  if (Array.isArray(v)) {
    throw new TypeError('dbcert: parameter ' + (i + 1) + ' is an array, but its ? is not in ' +
                        'the place of a table, as in from ?');
  }
  if (typeof v === 'boolean') return v ? 'true' : 'false';
  if (typeof v === 'number' || typeof v === 'bigint') {
    if (typeof v === 'number' && !Number.isSafeInteger(v)) {
      throw new TypeError('dbcert: parameter ' + (i + 1) + ' is ' + v +
                          '; an int parameter must be an integer within ±(2^53 − 1)');
    }
    const n = BigInt(v);
    // An integer literal is read into an OCaml int, which has 32 bits in
    // dbcert.js (DECISIONS D35); a larger one fails with "int_of_string".
    if (n > 2147483647n || n < -2147483647n) {
      throw new RangeError('dbcert: parameter ' + (i + 1) + ' is ' + n +
                           '; integer literals, and so int parameters, must be within ±2147483647');
    }
    return n < 0n ? '(- ' + (-n) + ')' : String(n);
  }
  if (typeof v === 'string') {
    return "'" + v.replace(/\\/g, '\\\\').replace(/'/g, "\\'")
                  .replace(/\n/g, '\\n').replace(/\t/g, '\\t') + "'";
  }
  throw new TypeError('dbcert: parameter ' + (i + 1) + ' is ' + describe(v) +
                      '; it must be a number, a bigint, a string, a boolean or null');
}

/* The text #declare parses for SQL with placeholders: each `?` becomes
 * `0`, or `p` in the place of a table, of the same length, so that the
 * line and column of a syntax error are those of the caller's text. */
function parseable(sql: string): string {
  let out = sql;
  for (const p of placeholders(sql)) {
    out = out.slice(0, p.at) + (p.table ? 'p' : '0') + out.slice(p.at + 1);
  }
  return out;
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
 * property some row has, typed by its non-null values. */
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
      if (!types.has(k)) {
        if (!isName(k)) {
          throw new TypeError('dbcert: ' + param + ' has a column ' + JSON.stringify(k) +
                              ', which SQL cannot name');
        }
        types.set(k, null);
      }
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

/* SQL text with its parameters in place: values as literals, and tables
 * under a name of their own, with their columns and rows. */
interface Bound { text: string; tables: Schema; rows: { [table: string]: Row[] } }

function bind(sql: string, params: Parameter[] | undefined, schema: Schema): Bound {
  const at = placeholders(sql);
  if (!Array.isArray(params ?? [])) {
    throw new TypeError('dbcert: the parameters must be an array');
  }
  const given = params === undefined ? 0 : params.length;
  if (given !== at.length) {
    throw new TypeError('dbcert: the query has ' + at.length + ' parameter' +
                        (at.length === 1 ? '' : 's') + ', ' + given + ' given');
  }
  const bound: Bound = { text: '', tables: {}, rows: {} };
  let from = 0;
  at.forEach((p, i) => {
    const v = params![i];
    let replacement: string;
    if (p.table) {
      if (!Array.isArray(v)) {
        throw new TypeError('dbcert: parameter ' + (i + 1) + ' is in the place of a table, ' +
                            'so it must be an array of rows, not ' + describe(v));
      }
      let name = 'dbcert_param_' + (i + 1);
      while (hasOwn(schema, name)) name += '_';
      bound.tables[name] = inferColumns(v, i);
      bound.rows[name] = v;
      replacement = name;
    } else {
      replacement = literal(v, i);
    }
    bound.text += sql.slice(from, p.at) + replacement;
    from = p.at + 1;
  });
  bound.text += sql.slice(from);
  return bound;
}

export class DBCert {
  /** The rows of each table, by name: plain objects, one property per
   *  column.  A table's rows are checked against its declaration every
   *  time a query reads it. */
  tables: { [table: string]: Row[] } = {};

  readonly #compiler: Compiler;
  readonly #bigints: boolean;
  #schema: Schema = {};
  readonly #cache = new Map<string, { query: Query; columns: Column[] }>();
  static readonly #cacheSize = 256;

  constructor(options: Options = {}) {
    this.#compiler = options.compiler ?? defaultCompiler();
    this.#bigints = options.integers === 'bigint';
  }

  /** The declared tables and their columns, in declaration order. */
  get schema(): Schema {
    return JSON.parse(JSON.stringify(this.#schema)) as Schema;
  }

  /**
   * Runs SQL text: any number of `create table` statements and at most
   * one query, with `?` placeholders for `params`: a value, or, in the
   * place of a table (`from ?`), an array of rows, whose columns are
   * told from the rows.  Declared tables are added to the schema, and get
   * an empty `tables` entry if they have none.  Returns the query's rows,
   * or, without a query, the number of tables declared.
   */
  exec(sql: string, params?: Parameter[]): Row[] | number {
    if (typeof sql !== 'string') throw new TypeError('dbcert: the SQL must be a string');
    const declared = this.#declareWithPlaceholders(sql);
    const bound = bind(sql, params, { ...this.#schema, ...declared.tables });
    if (declared.queries === 0) {
      this.#addTables(declared.tables);
      return Object.keys(declared.tables).length;
    }
    if (declared.queries > 1) {
      throw new SQLError('exec runs at most one query; this text has ' + declared.queries);
    }
    const compiled = this.#compile(schemaText({ ...this.#schema, ...bound.tables }) + bound.text);
    this.#addTables(declared.tables);
    return this.#run(compiled.query, compiled.columns, { ...this.#schema, ...bound.tables },
                     bound.rows);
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
    if (typeof sql !== 'string') throw new TypeError('dbcert: the SQL must be a string');
    const declared = this.#declareWithPlaceholders(sql);
    if (Object.keys(declared.tables).length > 0) {
      throw new SQLError('compile takes a query only; declare tables with exec');
    }
    if (declared.queries !== 1) {
      throw new SQLError('compile takes exactly one query; this text has ' + declared.queries);
    }
    const schema = this.#schema;
    const at = placeholders(sql);
    if (at.length === 0) {
      const { query, columns } = this.#compile(schemaText(schema) + sql);
      return (params?: Parameter[]) => {
        bind(sql, params, schema);
        return this.#run(query, columns, schema);
      };
    }
    if (!at.some(p => p.table)) {
      this.#compile(schemaText(schema) + bind(sql, at.map(() => null), schema).text);
    }
    return (params?: Parameter[]) => {
      const bound = bind(sql, params, schema);
      const tables = { ...schema, ...bound.tables };
      const { query, columns } = this.#compile(schemaText(tables) + bound.text);
      return this.#run(query, columns, tables, bound.rows);
    };
  }

  /**
   * The text of an ES module that runs `sql` without compiling anything
   * at run time: for pages whose Content-Security-Policy forbids
   * evaluating code (`new Function`).  Write it to a file ahead of time,
   * import it, and pass it to `load`.  The query takes no parameters.
   */
  precompile(sql: string): string {
    if (placeholders(sql).length > 0) {
      throw new SQLError('a precompiled query cannot take parameters');
    }
    const declared = this.#declare(sql);
    if (Object.keys(declared.tables).length > 0 || declared.queries !== 1) {
      throw new SQLError('precompile takes exactly one query, and no create table');
    }
    const r = this.#compiler.compile(schemaText(this.#schema) + sql);
    if (r.error !== undefined) throw new SQLError(r.error);
    const { code, columns, tables } = r.ok;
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
      bind('', params, {});
      return this.#run(module.query, module.columns, module.tables);
    };
  }

  /* #declare on the caller's text, its placeholders replaced by what
   * parseable puts there; a syntax error at one of them names the `?`. */
  #declareWithPlaceholders(sql: string): { tables: Schema; queries: number } {
    try {
      return this.#declare(parseable(sql));
    } catch (e) {
      const m = e instanceof SQLError &&
        /^Syntax error at line (\d+), column (\d+), at "[0p]"\./.exec(e.message);
      if (m) {
        const line = sql.split('\n')[Number(m[1]) - 1] ?? '';
        if ([...line][Number(m[2]) - 1] === '?') {
          throw new SQLError(e.message.replace(/at "[0p]"\./, 'at "?".'));
        }
      }
      throw e;
    }
  }

  #declare(sql: string): { tables: Schema; queries: number } {
    const r = this.#compiler.declare(sql);
    if (r.error !== undefined) throw new SQLError(r.error);
    const seen = new Set<string>();
    for (const t of Object.keys(r.ok.tables)) {
      if (hasOwn(this.#schema, t) || seen.has(t)) {
        throw new SQLError('table ' + t + ' is already declared');
      }
      seen.add(t);
    }
    return r.ok;
  }

  #addTables(tables: Schema): void {
    for (const [t, cols] of Object.entries(tables)) {
      this.#schema[t] = cols;
      if (!hasOwn(this.tables, t)) this.tables[t] = [];
    }
  }

  #compile(text: string): { query: Query; columns: Column[] } {
    const cached = this.#cache.get(text);
    if (cached !== undefined) return cached;
    const r = this.#compiler.compile(text);
    if (r.error !== undefined) throw new SQLError(r.error);
    checkNames(r.ok.columns);
    const compiled = { query: loadQuery(r.ok.code, this.#compiler.runtime), columns: r.ok.columns };
    if (this.#cache.size >= DBCert.#cacheSize) {
      this.#cache.delete(this.#cache.keys().next().value!);
    }
    this.#cache.set(text, compiled);
    return compiled;
  }

  /* Runs a compiled query.  The database is a proxy that encodes, and
   * checks, a table only when the query reads it: the compiled code reads
   * a table t as recDot(constants0, "t"), an own-property lookup.  The
   * rows of a table given as a parameter are in `params`. */
  #run(query: Query, columns: Column[], schema: Schema,
       params: { [table: string]: Row[] } = {}): Row[] {
    const encoded = new Map<string, unknown>();
    const read = (t: string): unknown => {
      if (!encoded.has(t)) {
        const rows = hasOwn(params, t) ? params[t] : this.tables[t];
        encoded.set(t, encodeTable(t, schema[t], rows));
      }
      return encoded.get(t);
    };
    const db = new Proxy({}, {
      getOwnPropertyDescriptor: (_target, t) =>
        typeof t === 'string' && hasOwn(schema, t)
          ? { value: read(t), writable: false, enumerable: true, configurable: true }
          : undefined,
      has: (_target, t) => typeof t === 'string' && hasOwn(schema, t),
      get: (_target, t) => typeof t === 'string' && hasOwn(schema, t) ? read(t) : undefined,
    });
    const result = query(db) as { $coll: { [key: string]: { $left?: unknown } }[] };
    return result.$coll.map(row => {
      const out: Row = {};
      for (const c of columns) {
        const cell = row[c.key];
        out[c.name] = hasOwn(cell, '$left') ? this.#decode(cell.$left, c) : null;
      }
      return out;
    });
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

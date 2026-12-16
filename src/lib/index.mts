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
 * and from the encoding the compiled code uses, and substitutes
 * parameters.  The queries themselves are compiled by dbcert.js and run
 * as compiled.  INSERT, UPDATE and DELETE are the library's own, and
 * change `tables` in plain JavaScript (D46); their WHERE conditions, SET
 * expressions and INSERT ... SELECT queries are compiled by dbcert.js.
 *
 * No I/O and no Node.js API: the same module runs in a browser, given
 * the compiler (a `<script src="dbcert.js">` defines it as the global
 * `dbcert`).
 */

import { loadQuery, moduleSource, type Query } from '../runtime/loader.mjs';
import { isDML, parseDML, type DML, type Simple, type Slice } from './dml.mjs';
import {
  incomplete, isName, lexingError, lineColumn, offsetOf, placeholders, SQLError, statements,
  tokenize,
  type StatementTokens, type Token,
} from './sql.mjs';

export { SQLError };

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

function checkCount(wanted: number, params: Parameter[] | undefined): void {
  if (!Array.isArray(params ?? [])) {
    throw new TypeError('dbcert: the parameters must be an array');
  }
  const given = params === undefined ? 0 : params.length;
  if (given !== wanted) {
    throw new TypeError('dbcert: the query has ' + wanted + ' parameter' +
                        (wanted === 1 ? '' : 's') + ', ' + given + ' given');
  }
}

/* `index(i)` is the place of the i-th parameter in those the caller
 * gave, for messages, when these are the parameters of a part of a
 * longer text. */
function bind(sql: string, params: Parameter[] | undefined, schema: Schema,
              index = (i: number) => i): Bound {
  const at = placeholders(sql);
  checkCount(at.length, params);
  const bound: Bound = { text: '', tables: {}, rows: {} };
  let from = 0;
  at.forEach((p, i) => {
    const v = params![i];
    let replacement: string;
    if (p.table) {
      if (!Array.isArray(v)) {
        throw new TypeError('dbcert: parameter ' + (index(i) + 1) + ' is in the place of a ' +
                            'table, so it must be an array of rows, not ' + describe(v));
      }
      let name = 'dbcert_param_' + (index(i) + 1);
      while (hasOwn(schema, name)) name += '_';
      bound.tables[name] = inferColumns(v, index(i));
      bound.rows[name] = v;
      replacement = name;
    } else {
      replacement = literal(v, index(i));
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
  /* What exec has replaced in `tables`, to put back if it fails. */
  #saved: Map<string, { had: boolean; rows: Row[] }> | undefined;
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
   * arrays and rows they replace as they were.  The conditions and
   * expressions in them are compiled by the verified compiler.
   */
  exec(sql: string, params?: Parameter[]): Row[] | number {
    if (typeof sql !== 'string') throw new TypeError('dbcert: the SQL must be a string');
    const stmts = statements(sql);
    // The compiler checks the text that is not DML, the DML blanked out so
    // that its line and column numbers stay those of `sql`.
    const declared = this.#declareWithPlaceholders(blank(sql, stmts.filter(isDML)));
    if (declared.queries > 1) {
      throw new SQLError('exec runs at most one query; this text has ' + declared.queries);
    }
    const parsed = new Map<StatementTokens, DML>();
    for (const st of stmts) {
      if (!isDML(st)) continue;
      const lexing = lexingError(sql, st);
      if (lexing !== undefined) throw lexing;
      if (!st.complete) throw incomplete(sql, st);
      parsed.set(st, parseDML(sql, st));
    }
    const at = placeholders(sql);
    checkCount(at.length, params);
    const marks = at.map(p => p.at);
    const tables = Object.keys(declared.tables);
    return this.#atomically(() => {
      let rows: Row[] | undefined;
      let changed = 0;
      let creates = 0;
      for (const st of stmts) {
        const dml = parsed.get(st);
        if (dml !== undefined) {
          changed += this.#dml(sql, dml, marks, params ?? []);
        } else if (st.tokens[0].kind === 'word' && st.tokens[0].text === 'create') {
          const t = tables[creates++];
          this.#addTables({ [t]: declared.tables[t] });
        } else if (st.tokens.length > 1) {
          const first = marks.findIndex(m => m >= st.start);
          const n = marks.filter(m => m >= st.start && m < st.end).length;
          const bound = bind(sql.slice(st.start, st.end), (params ?? []).slice(first, first + n),
                             this.#schema, i => first + i);
          const schema = { ...this.#schema, ...bound.tables };
          const compiled = this.#compile(schemaText(schema) + bound.text);
          rows = this.#run(compiled.query, compiled.columns, schema, bound.rows);
        }
      }
      return rows ?? (parsed.size > 0 ? changed : creates);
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
    if (typeof sql !== 'string') throw new TypeError('dbcert: the SQL must be a string');
    rejectDML(sql, 'compile');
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
    rejectDML(sql, 'precompile');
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
      // The compiler knows INSERT as a keyword, and says so for INSERT in
      // upper case; UPDATE and DELETE are the library's.
      const v = e instanceof SQLError && /^Syntax error .*, at "(UPDATE|DELETE|Update|Delete)"\.$/.exec(e.message);
      if (v) {
        throw new SQLError(e.message + ' Keywords are lower case in dbcert: write ' +
                           v[1].toLowerCase() + '.');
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

  /* Runs an INSERT, UPDATE or DELETE (unverified, DECISIONS D46), whose
   * `?` are those at `marks`, the i-th standing for params[i]; returns
   * the number of rows it changed. */
  #dml(sql: string, dml: DML, marks: number[], params: Parameter[]): number {
    const t = dml.table.text;
    const what = (dml.kind === 'insert' ? 'INSERT INTO ' : dml.kind === 'update' ? 'UPDATE ' :
                  'DELETE FROM ') + t;
    if (!hasOwn(this.#schema, t)) {
      throw new SQLError('Unknown table ' + t + ': no CREATE TABLE declares it.');
    }
    const columns = this.#schema[t];
    const rows: unknown = this.tables[t];
    if (!Array.isArray(rows)) {
      throw new TypeError('dbcert: tables.' + t + ' must be an array of rows, not ' + describe(rows));
    }
    const column = (tok: Token): ColumnDeclaration => {
      const c = columns.find(c => c.name === tok.text);
      if (c === undefined) throw new SQLError(what + ': table ' + t + ' has no column ' + tok.text + '.');
      return c;
    };
    const distinct = (toks: Token[]) => {
      const seen = new Set<string>();
      for (const tok of toks) {
        if (seen.has(tok.text)) throw new SQLError(what + ' names column ' + tok.text + ' twice.');
        seen.add(tok.text);
      }
    };
    const value = (v: Simple, c: ColumnDeclaration): Value => this.#simple(what, v, c, marks, params);
    // A query made of `gen`, over the tables, `t` as in `schema` and
    // `given`, if given.
    const query = (gen: Generated, schema = this.#schema, given: { [t: string]: Row[] } = {}) =>
      this.#generated(gen, marks, params, schema, given);

    if (dml.kind === 'insert') {
      const targets = dml.columns === undefined ? columns : dml.columns.map(column);
      if (dml.columns !== undefined) distinct(dml.columns);
      const added: Row[] = [];
      const row = (values: (j: number) => Value) => {
        const r: Row = {};
        for (const c of columns) r[c.name] = null;
        targets.forEach((c, j) => { r[c.name] = values(j); });
        added.push(r);
      };
      if (dml.values !== undefined) {
        dml.values.forEach((vs, i) => {
          if (vs.length !== targets.length) {
            throw new SQLError(what + ': row ' + (i + 1) + ' of VALUES has ' + vs.length +
                               ' value' + (vs.length === 1 ? '' : 's') + ', for ' + targets.length +
                               ' column' + (targets.length === 1 ? '' : 's') + '.');
          }
          row(j => value(vs[j], targets[j]));
        });
      } else {
        const result = query(new Generated(sql).slice(dml.select!).glue(';', dml.end.start));
        if (result.columns.length !== targets.length) {
          throw new SQLError(what + ': the query gives ' + result.columns.length + ' column' +
                             (result.columns.length === 1 ? '' : 's') + ', for ' + targets.length + '.');
        }
        result.columns.forEach((rc, j) => {
          if (rc.type !== targets[j].type) {
            throw new SQLError(what + ': column ' + rc.name + ' of the query is ' + rc.type +
                               ', but column ' + targets[j].name + ' is ' + targets[j].type + '.');
          }
        });
        for (const r of result.rows) row(j => r[result.columns[j].name]);
      }
      this.#setRows(t, [...rows, ...added]);
      return added.length;
    }

    if (dml.kind === 'delete' && dml.where === undefined) {
      this.#setRows(t, []);
      return rows.length;
    }

    // The rows WHERE keeps, and the values SET computes, come from a query
    // the verified compiler translates, over the table with one more
    // column, the place of each row.
    let place = 'dbcert_row';
    while (columns.some(c => c.name === place)) place += '_';
    const schema = { ...this.#schema, [t]: [...columns, { name: place, type: 'int' as const }] };
    const numbered = rows.map((r: unknown, i: number): Row => {
      if (r === null || typeof r !== 'object' || Array.isArray(r)) {
        throw new TypeError('dbcert: row ' + i + ' of ' + t + ' must be an object, not ' + describe(r));
      }
      if (hasOwn(r, place)) {
        throw new TypeError('dbcert: row ' + i + ' of ' + t + ' has a column ' +
                            JSON.stringify(place) + ' that the table does not declare');
      }
      return { ...(r as Row), [place]: i };
    });
    const gen = new Generated(sql).glue('select ' + place, dml.table.start);
    const computed = dml.kind === 'update'
      ? dml.set.filter((s): s is { column: Token; value: Slice; next: Token } => !('kind' in s.value))
      : [];
    if (dml.kind === 'update') {
      distinct(dml.set.map(s => s.column));
      dml.set.forEach(s => column(s.column));
      computed.forEach((s, j) => {
        gen.glue(', ', s.value.start).slice(s.value).glue(' as dbcert_set_' + (j + 1), s.next.start);
      });
    }
    gen.glue(' from ' + t, dml.where?.start ?? dml.end.start);
    if (dml.where !== undefined) gen.glue(' where ', dml.where.start).slice(dml.where);
    gen.glue(';', dml.end.start);
    const result = query(gen, schema, { [t]: numbered });
    const chosen = new Map<number, Row>(result.rows.map(r => [Number(r[place]), r]));

    if (dml.kind === 'delete') {
      this.#setRows(t, rows.filter((_r: unknown, i: number) => !chosen.has(i)));
      return chosen.size;
    }
    computed.forEach((s, j) => {
      const c = column(s.column);
      const type = result.columns[j + 1].type;
      if (type !== c.type) {
        throw new SQLError(what + ': SET ' + c.name + ' = ' + sql.slice(s.value.start, s.value.end) +
                           ' gives ' + type + ', but column ' + c.name + ' is ' + c.type + '.');
      }
    });
    const fixed: Row = {};
    for (const s of dml.set) {
      if ('kind' in s.value) fixed[s.column.text] = value(s.value, column(s.column));
    }
    this.#setRows(t, rows.map((r: Row, i: number) => {
      const r2 = chosen.get(i);
      if (r2 === undefined) return r;
      const changed: Row = { ...r, ...fixed };
      computed.forEach((s, j) => { changed[s.column.text] = r2['dbcert_set_' + (j + 1)]; });
      return changed;
    }));
    return chosen.size;
  }

  /* The value of a literal or a `?` of an INSERT or an UPDATE, for column
   * `c`. */
  #simple(what: string, v: Simple, c: ColumnDeclaration, marks: number[], params: Parameter[]): Value {
    let x: unknown;
    let label: string;
    if (v.kind === 'param') {
      const i = marks.indexOf(v.token.start);
      x = params[i] ?? null;
      label = 'parameter ' + (i + 1);
      if (x !== null && !['number', 'bigint', 'string', 'boolean'].includes(typeof x)) {
        throw new TypeError('dbcert: ' + label + ' is ' + describe(x) + (Array.isArray(x)
          ? ', but its ? is not in the place of a table, as in from ?'
          : '; it must be a number, a bigint, a string, a boolean or null'));
      }
    } else {
      x = v.value;
      label = v.token.text;
    }
    if (x === null) return null;
    const fits = c.type === 'int'
      ? typeof x === 'bigint' || (typeof x === 'number' && Number.isInteger(x))
      : typeof x === (c.type === 'text' ? 'string' : 'boolean');
    if (!fits) {
      throw new SQLError(what + ': column ' + c.name + ' is ' + c.type + ', not ' +
                         (v.kind === 'param' ? describe(x) + ' (' + label + ')' : label) + '.');
    }
    if (typeof x === 'number' && !Number.isSafeInteger(x)) {
      throw new RangeError('dbcert: ' + label + ' is ' + x + ', beyond ±(2^53 − 1); pass it as a bigint');
    }
    if (typeof x === 'bigint' && v.kind === 'literal' && !this.#bigints &&
        x <= BigInt(Number.MAX_SAFE_INTEGER) && x >= BigInt(Number.MIN_SAFE_INTEGER)) {
      return Number(x);
    }
    return x as Value;
  }

  /* Compiles and runs a query made by the library from parts of the
   * caller's text; a syntax error in it is reported at its place there. */
  #generated(gen: Generated, marks: number[], params: Parameter[], tables: Schema,
             given: { [t: string]: Row[] }): { rows: Row[]; columns: Column[] } {
    try {
      this.#declareWithPlaceholders(gen.text);
    } catch (e) {
      throw e instanceof SQLError ? gen.relocate(e) : e;
    }
    const inside = marks.flatMap((m, i) => gen.covers(m) ? [i] : []);
    const bound = bind(gen.text, inside.map(i => params[i]), tables, j => inside[j]);
    const schema = { ...tables, ...bound.tables };
    const compiled = this.#compile(schemaText(schema) + bound.text);
    return { rows: this.#run(compiled.query, compiled.columns, schema, { ...bound.rows, ...given }),
             columns: compiled.columns };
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

/* `sql` with the statements `stmts` blanked out: a space for each
 * character but line ends, so that the rest keeps its lines and columns. */
function blank(sql: string, stmts: StatementTokens[]): string {
  let out = '';
  let from = 0;
  for (const st of stmts) {
    out += sql.slice(from, st.start) + [...sql.slice(st.start, st.end)]
      .map(c => c === '\n' || c === '\r' ? c : ' ').join('');
    from = st.end;
  }
  return out + sql.slice(from);
}

/* compile and precompile take a query; INSERT, UPDATE and DELETE run
 * with exec. */
function rejectDML(sql: string, method: string): void {
  if (statements(sql).some(isDML)) {
    throw new SQLError(method + ' takes a query; run INSERT, UPDATE and DELETE with exec');
  }
}

/* The text of a query the library makes from glue of its own and slices
 * of the caller's text `sql`, with the place in `sql` each part comes
 * from: its own place for a slice; for glue, the place of what the
 * caller wrote there instead. */
class Generated {
  text = '';
  readonly #parts: { at: number; origin: number; slice: Slice | undefined }[] = [];
  constructor(readonly sql: string) {}

  glue(text: string, origin: number): this {
    this.#parts.push({ at: this.text.length, origin, slice: undefined });
    this.text += text;
    return this;
  }

  slice(slice: Slice): this {
    this.#parts.push({ at: this.text.length, origin: slice.start, slice });
    this.text += this.sql.slice(slice.start, slice.end);
    return this;
  }

  /* Whether offset `at` of `sql` is in one of the slices. */
  covers(at: number): boolean {
    return this.#parts.some(p => p.slice !== undefined && p.slice.start <= at && at < p.slice.end);
  }

  /* A syntax or lexing error in the text, moved to its place in `sql`:
   * in a slice, as it is; in glue, at what the caller wrote there,
   * without the compiler's hint, which is about the glue. */
  relocate(e: SQLError): SQLError {
    const l = /^Lexing error at line (\d+), column (\d+)(.*)$/s.exec(e.message);
    if (l) {
      const at = offsetOf(this.text, Number(l[1]), Number(l[2]));
      const { line, column } = lineColumn(this.sql, this.#origin(at).origin);
      return new SQLError('Lexing error at line ' + line + ', column ' + column + l[3]);
    }
    const m = /^Syntax error at line (\d+), column (\d+), at ("(?:[^"\\]|\\.)*")\.(.*)$/s.exec(e.message);
    if (!m) return e;
    const at = offsetOf(this.text, Number(m[1]), Number(m[2]));
    const { origin, part } = this.#origin(at);
    const { line, column } = lineColumn(this.sql, origin);
    const tok = tokenize(this.sql.slice(origin))[0];
    const shown = part.slice !== undefined ? m[3] + '.' + m[4]
      : (tok === undefined ? 'the end' : JSON.stringify(tok.text)) + '.';
    return new SQLError('Syntax error at line ' + line + ', column ' + column + ', at ' + shown);
  }

  /* The place in `sql` of offset `at` of the text, and the part it is in. */
  #origin(at: number) {
    let part = this.#parts[0];
    for (const p of this.#parts) if (p.at <= at) part = p;
    return { part, origin: part.slice !== undefined ? part.origin + (at - part.at) : part.origin };
  }
}

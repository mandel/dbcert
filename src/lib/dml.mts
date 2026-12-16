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
 * INSERT, UPDATE and DELETE, read by a parser of their own.  UNVERIFIED
 * (DECISIONS D46): the verified compiler translates queries, and these
 * statements change tables, which its semantics does not model.  This
 * module only reads their shape; the expressions of SET and WHERE, and
 * the query of INSERT ... SELECT, are kept as text, which the library
 * has the verified compiler translate (index.mts).
 *
 * ```
 * insert into t [(c, ...)] values (v, ...), ...;   v: a literal or ?
 * insert into t [(c, ...)] select ...;
 * update t set c = e, ... [where cond];
 * delete from t [where cond];
 * ```
 */

import { isName, keywords, syntaxError, type StatementTokens, type Token } from './sql.mjs';

/** A value of VALUES, or of SET when it is no more than that: a literal
 *  (an `int` is a bigint here) or a `?`. */
export type Simple =
  | { kind: 'literal'; value: bigint | string | boolean | null; token: Token }
  | { kind: 'param'; token: Token };

/** A part of the text, `[start, end)`, which the compiler is to read. */
export interface Slice { start: number; end: number }

export interface Insert {
  kind: 'insert'; table: Token; columns: Token[] | undefined;
  values: Simple[][] | undefined; select: Slice | undefined; end: Token;
}
export interface Update {
  kind: 'update'; table: Token;
  set: { column: Token; value: Simple | Slice; next: Token }[];
  where: Slice | undefined; end: Token;
}
export interface Delete { kind: 'delete'; table: Token; where: Slice | undefined; end: Token }
export type DML = Insert | Update | Delete;

/** Whether a statement is one of these: it starts with insert, update or
 *  delete, in lower case like the compiler's keywords. */
export function isDML(s: StatementTokens): boolean {
  const first = s.tokens[0];
  return first.kind === 'word' &&
    (first.text === 'insert' || first.text === 'update' || first.text === 'delete');
}

const isSymbol = (tok: Token, text: string) => tok.kind === 'symbol' && tok.text === text;
const isWord = (tok: Token, text: string) => tok.kind === 'word' && tok.text === text;

/** Reads a complete statement, `isDML`, of `sql`. */
export function parseDML(sql: string, s: StatementTokens): DML {
  const toks = s.tokens;
  let k = 0;
  const peek = () => toks[k];
  const fail = (hint: string): never => { throw syntaxError(sql, toks[k], hint); };
  const expect = (text: string, hint: string) => {
    if (!(isWord(peek(), text) || isSymbol(peek(), text))) fail(hint);
    k++;
  };
  const name = (what: string): Token => {
    const tok = peek();
    if (tok.kind !== 'word' || !isName(tok.text)) {
      fail(keywords.has(tok.text)
        ? tok.text + ' is a keyword; it cannot name ' + what + '.'
        : 'Expected the name of ' + what + '.');
    }
    k++;
    return tok;
  };
  /* The tokens up to the first, outside parentheses, that `stop`
   * accepts, as a slice; at least one. */
  const slice = (stop: (tok: Token) => boolean, what: string): Slice => {
    const first = k;
    let depth = 0;
    for (; ; k++) {
      const tok = peek();
      if (isSymbol(tok, ';') || (depth === 0 && stop(tok))) break;
      if (isSymbol(tok, '(')) depth++;
      else if (isSymbol(tok, ')')) depth--;
    }
    if (k === first) fail('Expected ' + what + '.');
    return { start: toks[first].start, end: toks[k - 1].end };
  };
  const simple = (): Simple | undefined => {
    const tok = peek();
    if (tok.kind === 'param') { k++; return { kind: 'param', token: tok }; }
    let value: bigint | string | boolean | null;
    if (tok.kind === 'int') value = BigInt(tok.text);
    else if (tok.kind === 'string') value = tok.value!;
    else if (isWord(tok, 'true')) value = true;
    else if (isWord(tok, 'false')) value = false;
    else if (isWord(tok, 'null')) value = null;
    else return undefined;
    k++;
    return { kind: 'literal', value, token: tok };
  };
  const where = (): Slice | undefined => {
    if (!isWord(peek(), 'where')) return undefined;
    k++;
    return slice(() => false, 'a condition after WHERE');
  };
  const end = () => {
    const tok = peek();
    if (!isSymbol(tok, ';')) fail('Expected the end of the statement, ;.');
    return tok;
  };

  const verb = toks[k++].text;
  if (verb === 'insert') {
    expect('into', 'INSERT is followed by INTO and a table: insert into t values (...);');
    const table = name('the table to insert into');
    let columns: Token[] | undefined;
    if (isSymbol(peek(), '(')) {
      k++;
      columns = [name('a column')];
      while (isSymbol(peek(), ',')) { k++; columns.push(name('a column')); }
      expect(')', 'Expected , or ) in the list of columns.');
    }
    if (isWord(peek(), 'select') || isSymbol(peek(), '(')) {
      const select = slice(() => false, 'a query');
      return { kind: 'insert', table, columns, values: undefined, select, end: end() };
    }
    expect('values', 'Expected VALUES (...), or a query: insert into ' + table.text +
           ' values (...); or insert into ' + table.text + ' select ...;');
    const values: Simple[][] = [];
    do {
      if (values.length > 0) k++;
      expect('(', 'Expected a row of values in parentheses: (1, \'x\', null).');
      const row: Simple[] = [];
      do {
        if (row.length > 0) k++;
        const v = simple();
        if (v === undefined) {
          fail('A value of INSERT ... VALUES is a literal or a ?; to compute values, ' +
               'use INSERT ... SELECT.');
        }
        row.push(v!);
      } while (isSymbol(peek(), ','));
      expect(')', 'Expected , or ) in a row of values.');
      values.push(row);
    } while (isSymbol(peek(), ','));
    return { kind: 'insert', table, columns, values, select: undefined, end: end() };
  }
  if (verb === 'update') {
    const table = name('the table to update');
    expect('set', 'Expected SET: update ' + table.text + ' set c = ...;');
    const set: Update['set'] = [];
    do {
      if (set.length > 0) k++;
      const column = name('a column to set');
      expect('=', 'Expected = after the column: set ' + column.text + ' = ....');
      const first = k;
      const v = simple();
      const stop = (tok: Token) => isSymbol(tok, ',') || isWord(tok, 'where');
      let value: Simple | Slice;
      if (v !== undefined && (stop(peek()) || isSymbol(peek(), ';'))) value = v;
      else { k = first; value = slice(stop, 'a value after ='); }
      set.push({ column, value, next: peek() });
    } while (isSymbol(peek(), ','));
    const w = where();
    return { kind: 'update', table, set, where: w, end: end() };
  }
  expect('from', 'DELETE is followed by FROM and a table: delete from t where ...;');
  const table = name('the table to delete from');
  const w = where();
  return { kind: 'delete', table, where: w, end: end() };
}

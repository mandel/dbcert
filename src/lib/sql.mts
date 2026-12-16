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
 * SQL text, as far as the library needs to read it itself: the tokens of
 * dbcert's lexer, and where the `?` placeholders are.  Unverified glue
 * (DECISIONS D45): the compiler reads every query it runs on its own, and
 * this module only decides what the library puts in place of a `?`.
 */

export type TokenKind = 'word' | 'int' | 'string' | 'param' | 'symbol';

/** A token, with where it is in the text: `[start, end)`.  For a string,
 *  `value` is its contents, escapes read. */
export interface Token { kind: TokenKind; text: string; start: number; end: number; value?: string }

/* The keywords of dbcert's lexer (SQLToNRACert's sql_lexer.mll), which
 * knows them in lower case only.  A column called one of these cannot be
 * named in SQL. */
export const keywords = new Set([
  'all', 'and', 'any', 'as', 'asc', 'avg', 'count', 'create', 'desc', 'distinct',
  'exists', 'from', 'having', 'in', 'like', 'max', 'min', 'not', 'or', 'select',
  'sum', 'table', 'true', 'false', 'where', 'union', 'intersect', 'except',
  'null', 'insert', 'into', 'values', 'integer', 'int', 'text', 'varchar',
  'boolean', 'bool', 'primary', 'foreign', 'key', 'references',
]);

const isDigit = (c: string | undefined) => c !== undefined && c >= '0' && c <= '9';
const isAlpha = (c: string | undefined) =>
  c !== undefined && ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'));

/** Whether `name` can name a table or a column in SQL. */
export function isName(name: string): boolean {
  return /^[A-Za-z][A-Za-z0-9_]*$/.test(name) && !keywords.has(name);
}

/**
 * The tokens of `sql`, as dbcert's lexer reads it: blanks and `--`
 * comments skipped; strings in single quotes with the escapes `\'`, `\\`,
 * `\n` and `\t` (any other backslash is kept); `-` followed by digits is
 * part of the integer; `?` is a placeholder.  It does not report errors:
 * the compiler reports them, with their position, when it reads the
 * same text.
 */
export function tokenize(sql: string): Token[] {
  const out: Token[] = [];
  let i = 0;
  while (i < sql.length) {
    const c = sql[i];
    if (c === ' ' || c === '\t' || c === '\n' || c === '\r') { i++; continue; }
    if (c === '-' && sql[i + 1] === '-') {
      while (i < sql.length && sql[i] !== '\n' && sql[i] !== '\r') i++;
      continue;
    }
    const start = i;
    if (c === "'") {
      let value = '';
      for (i++; i < sql.length && sql[i] !== "'" && sql[i] !== '\n'; i++) {
        const e = sql[i + 1];
        if (sql[i] === '\\' && (e === "'" || e === '\\' || e === 'n' || e === 't')) {
          value += e === 'n' ? '\n' : e === 't' ? '\t' : e;
          i++;
        } else {
          value += sql[i];
        }
      }
      if (sql[i] === "'") i++;
      out.push({ kind: 'string', text: sql.slice(start, i), start, end: i, value });
    } else if (isDigit(c) || (c === '-' && isDigit(sql[i + 1]))) {
      for (i++; isDigit(sql[i]); i++);
      out.push({ kind: 'int', text: sql.slice(start, i), start, end: i });
    } else if (isAlpha(c)) {
      for (i++; isAlpha(sql[i]) || isDigit(sql[i]) || sql[i] === '_'; i++);
      out.push({ kind: 'word', text: sql.slice(start, i), start, end: i });
    } else if (c === '?') {
      i++;
      out.push({ kind: 'param', text: '?', start, end: i });
    } else {
      const two = sql.slice(i, i + 2);
      i += two === '<=' || two === '>=' || two === '<>' ? 2 : 1;
      out.push({ kind: 'symbol', text: sql.slice(start, i), start, end: i });
    }
  }
  return out;
}

/** A `?` placeholder: where it is, and whether it stands for a table
 *  (`from ?`, `from t, ?`, `table ?`) rather than a value. */
export interface Placeholder { at: number; table: boolean }

/* The words that start a clause: the one last seen at a given depth of
 * parentheses tells whether a `,` there separates items of FROM. */
const clauses = new Set(['select', 'from', 'where', 'group', 'having', 'order',
                         'union', 'intersect', 'except', 'values', 'set']);

/** The placeholders of `sql`, in order. */
export function placeholders(sql: string): Placeholder[] {
  const tokens = tokenize(sql);
  const clause: (string | undefined)[] = [undefined];
  const out: Placeholder[] = [];
  tokens.forEach((tok, k) => {
    if (tok.kind === 'symbol' && tok.text === '(') clause.push(undefined);
    else if (tok.kind === 'symbol' && tok.text === ')') { if (clause.length > 1) clause.pop(); }
    else if (tok.kind === 'symbol' && tok.text === ';') clause[clause.length - 1] = undefined;
    else if (tok.kind === 'word' && clauses.has(tok.text)) clause[clause.length - 1] = tok.text;
    else if (tok.kind === 'param') {
      const prev = tokens[k - 1];
      const table = prev !== undefined &&
        ((prev.kind === 'word' && (prev.text === 'from' || prev.text === 'table')) ||
         (prev.kind === 'symbol' && prev.text === ',' && clause[clause.length - 1] === 'from'));
      out.push({ at: tok.start, table });
    }
  });
  return out;
}

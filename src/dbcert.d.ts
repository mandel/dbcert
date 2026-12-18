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

/* Types for dbcert.js, the compiler built by js_of_ocaml (make -C src
 * js), from src/extraction/dbcertJS.ml.  It is a CommonJS module: from
 * an ES module, import it whole (`import compiler from
 * 'dbcert/compiler'`), since its properties are set at run time and
 * Node.js cannot tell them as named exports. */

import type { Compiled, Compiler, Schema } from './lib/index.mjs';

type Result<T> = { ok: T; error?: undefined } | { ok?: undefined; error: string };

declare const dbcert: Compiler & {
  /** The JavaScript of the one query in `sql`, compiled against the
   *  tables its CREATE TABLE statements declare. */
  compileSQL(sql: string): Result<string>;
  /** The same, with the result's columns and the schema. */
  compile(sql: string): Result<Compiled>;
  /** Parses `sql` without compiling it: the tables it declares, and the
   *  number of queries. */
  declare(sql: string): Result<{ tables: Schema; queries: number }>;
};

export = dbcert;

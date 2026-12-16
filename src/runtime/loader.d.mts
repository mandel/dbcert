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

/* Types for loader.mjs, which stays plain JavaScript. */

/** A compiled query: it takes the database, in the runtime's encoding,
 *  and returns the result's rows, in that encoding too. */
export type Query = (db: unknown) => unknown;

/** The query function for `code`, given the Q*cert `runtime` it calls,
 *  evaluated with `new Function`. */
export function loadQuery(code: string, runtime: string): Query;

/** The text of an ES module exporting `query`: the precompiled mode. */
export function moduleSource(code: string, runtime: string): string;

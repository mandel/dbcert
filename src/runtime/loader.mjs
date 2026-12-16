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

/* Turning compiled JavaScript into something that runs.
 *
 * The compiler's output (dbcert without -link, or compileSQL in
 * dbcert.js) is the text of one function declaration, `function query(...)`,
 * which calls the functions of the Q*cert runtime by name.  Both are text;
 * there are two ways to make them a function:
 *
 * - loadQuery evaluates them with `new Function`, in a scope of their own,
 *   so nothing reaches the global scope.  That is evaluation of code at
 *   run time, which a Content-Security-Policy without 'unsafe-eval'
 *   forbids.
 * - moduleSource writes them out as an ES module that exports `query`.
 *   Produced ahead of time (or with `dbcert -esm`), it is loaded with an
 *   ordinary `import`, which such a policy allows.  This is the
 *   precompiled mode.
 *
 * Either way the result is the function queryExec (queryExec.mjs) takes.
 * Neither checks the code: it must come from dbcert, never from the
 * user, since it runs with the page's privileges.
 *
 * An ES module with no global state and no Node.js API. */

function checkText(name, value) {
    if (typeof value !== 'string') {
        throw new TypeError('dbcert: ' + name + ' must be a string');
    }
}

/* The query function for `code`, given the Q*cert `runtime` it calls. */
export function loadQuery(code, runtime) {
    checkText('code', code);
    checkText('runtime', runtime);
    return new Function(
        '"use strict";\n' + runtime + '\n' + code + '\nreturn query;')();
}

/* The text of an ES module exporting `query`, for the precompiled mode:
 * the same text `dbcert -esm` writes. */
export function moduleSource(code, runtime) {
    checkText('code', code);
    checkText('runtime', runtime);
    return runtime + code + 'export { query };\n';
}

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

// How input values are encoded for the compiled query: SQL NULL is
// { $right: null }, any other value is { $left: value }, with { $nat: n }
// read as the BigInt n.  Only null (and undefined, which JSON cannot
// carry) are NULL; 0, "" and false are values.

const assert = require('assert');
const { inputDB } = require('../runtime/queryExec');

const row = inputDB({ t: [ {
    zero: 0, zerof: 0.0, empty: '', no: false,
    nat0: { $nat: 0 }, name: 'John', missing: null, undef: undefined,
} ] }).t.$coll[0];

const cases = [
    ['zero',    { $left: 0 }],
    ['zerof',   { $left: 0 }],
    ['empty',   { $left: '' }],
    ['no',      { $left: false }],
    ['nat0',    { $left: 0n }],
    ['name',    { $left: 'John' }],
    ['missing', { $right: null }],
    ['undef',   { $right: null }],
];

const show = v => JSON.stringify(v, (k, x) => typeof x === 'bigint' ? x + 'n' : x);

let failures = 0;
for (const [column, expected] of cases) {
    try {
        assert.deepStrictEqual(row['t.' + column], expected);
        console.log('ok   ' + column);
    } catch (e) {
        failures++;
        console.log('FAIL ' + column + ': got ' + show(row['t.' + column])
                    + ', expected ' + show(expected));
    }
}
console.log(cases.length + ' checks, ' + failures + ' failures');
process.exit(failures === 0 ? 0 : 1);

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
const fs = require('fs');
const path = require('path');

const runtimeFile = path.join(__dirname, '..', 'runtime', 'queryExec.mjs');

async function main() {
    const { inputDB, outputTable } = await import(runtimeFile);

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

    // Output: { $right: d } is NULL whatever d is.  The verified encoding
    // puts a default of the column's type in d (DECISIONS D39).
    const out = outputTable({ $length: 1, $coll: [ {
        i: { $right: 0n }, s: { $right: '' }, b: { $right: true },
        n: { $right: null }, v: { $left: 0n }, f: { $left: false },
    } ] })[0];
    for (const [column, expected] of [
        ['i', null], ['s', null], ['b', null], ['n', null],
        ['v', { $nat: 0 }], ['f', false],
    ]) {
        try {
            assert.deepStrictEqual(out[column], expected);
            console.log('ok   output ' + column);
        } catch (e) {
            failures++;
            console.log('FAIL output ' + column + ': got ' + show(out[column])
                        + ', expected ' + show(expected));
        }
    }
    const outputChecks = 6;

    // The modules must not lean on Node.js, so that browsers can load it, and
    // must not leave anything in the global scope.  As an ES module it is
    // strict, so an implicit global would have thrown above already.
    const extra = [];
    for (const file of ['queryExec.mjs', 'loader.mjs']) {
        const source = fs.readFileSync(path.join(path.dirname(runtimeFile), file), 'utf8');
        for (const [name, pattern] of [
            ['no require',      /\brequire\s*\(/],
            ['no module.exports', /\bmodule\.exports\b/],
            ['no process',      /\bprocess\./],
            ['no Buffer',       /\bBuffer\b/],
            ['no globalThis',   /\bglobalThis\b/],
        ]) {
            extra.push([file + ': ' + name, () => assert.ok(!pattern.test(source))]);
        }
    }
    extra.push(['no global left behind', () => {
        for (const g of ['column', 'tableName']) assert.ok(!(g in globalThis), g);
    }]);
    for (const [name, check] of extra) {
        try { check(); console.log('ok   ' + name); }
        catch (e) { failures++; console.log('FAIL ' + name); }
    }

    const total = cases.length + outputChecks + extra.length;
    console.log(total + ' checks, ' + failures + ' failures');
    process.exit(failures === 0 ? 0 : 1);
}

main();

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

// Property tests of the Q*cert JavaScript runtime that dbcert links into
// the code it generates (DECISIONS D50).  The runtime is trusted, not
// verified: the proofs say what the Coq operators compute, and the runtime
// has to compute the same.  These properties check the operators that
// SQL's set operations and aggregates compile to against their Coq
// definitions (Q*cert's Utils/Bag.v).  Run from the src/ directory, after
// make js and npm ci --prefix tests:
//   node tests/test_runtime.mjs [runs]

import path from 'node:path';
import url from 'node:url';
import { createRequire } from 'node:module';
import fc from 'fast-check';

const src = path.join(path.dirname(url.fileURLToPath(import.meta.url)), '..');
const { runtime } = createRequire(import.meta.url)(path.join(src, 'dbcert.js'));
const R = new Function(runtime + '\nreturn { compare, equal, union, minus, min, max, natMin, natMax, natSum, boxColl, unboxColl, collLength };')();

const numRuns = Number(process.argv[2] ?? 1000);

let checks = 0;
let failures = 0;
function property(name, prop) {
  try {
    fc.assert(prop, { numRuns });
    checks++;
    console.log('ok   ' + name);
  } catch (e) {
    failures++;
    console.log('FAIL ' + name + '\n     ' + String(e.message).split('\n').slice(0, 8).join('\n     '));
  }
}

// Values as the compiled code sees them: integers are BigInts; options
// (what SQL values compile to) are {$left: v} and {$right: v}; records
// have their own fields; collections are arrays.
const leaf = fc.oneof(fc.bigInt({ min: -2n, max: 2n }), fc.constantFrom('', 'a'), fc.boolean());
const { value } = fc.letrec(tie => ({
  value: fc.oneof({ depthSize: 'small' }, leaf,
    fc.record({ $left: tie('value') }), fc.record({ $right: tie('value') }),
    fc.dictionary(fc.constantFrom('a', 'b', 'c'), tie('value'), { maxKeys: 3 }),
    fc.array(tie('value'), { maxLength: 3 })),
}));
// Bags, weighted toward rows that are options of a few values, so that the
// same value often appears on both sides.
const bag = fc.array(fc.oneof(leaf, fc.record({ $left: leaf }), fc.record({ $right: leaf }), value), { maxLength: 8 });
const ints = fc.array(fc.bigInt({ min: -3n, max: 3n }), { maxLength: 6 });

const items = b => R.unboxColl(b).slice(0, R.collLength(b));
const occurrences = (b, x) => b.filter(y => R.equal(x, y)).length;

// The operators that union, except and intersect compile to, by the
// multiplicity they give each value: Bag.v's bunion, bminus, bmin, and
// bmax, which no SQL construct uses but which shares their merge.
function multiplicities(op, f) {
  return fc.property(bag, bag, (a, b) => {
    const r = items(R[op](R.boxColl(a.slice()), R.boxColl(b.slice())));
    return [...a, ...b, ...r].every(x => occurrences(r, x) === f(occurrences(a, x), occurrences(b, x)));
  });
}

// minus, min and max sort their arguments with compare and merge them,
// which needs compare to be a total order.
property('compare is antisymmetric', fc.property(value, value, (x, y) => Math.sign(R.compare(x, y)) === -Math.sign(R.compare(y, x))));
property('compare is transitive', fc.property(value, value, value,
  (x, y, z) => !(R.compare(x, y) <= 0 && R.compare(y, z) <= 0) || R.compare(x, z) <= 0));
property('compare is 0 exactly on equal values', fc.property(value, value,
  (x, y) => (R.compare(x, y) === 0) === (JSON.stringify(canon(x)) === JSON.stringify(canon(y)))));
property('union is bunion: m + n copies', multiplicities('union', (m, n) => m + n));
property('minus is bminus: max(0, m - n) copies', multiplicities('minus', (m, n) => Math.max(0, m - n)));
property('min is bmin: min(m, n) copies', multiplicities('min', Math.min));
property('max is bmax: max(m, n) copies', multiplicities('max', Math.max));
// The aggregates max and sum: bnummax, and the sum of a bag of Z, both 0
// on the empty bag; min is bnummin, for completeness.
property('natMax is bnummax', fc.property(ints, a => R.natMax(R.boxColl(a.slice())) === (a.length ? a.reduce((x, y) => (y > x ? y : x)) : 0n)));
property('natMin is bnummin', fc.property(ints, a => R.natMin(R.boxColl(a.slice())) === (a.length ? a.reduce((x, y) => (y < x ? y : x)) : 0n)));
property('natSum is the sum', fc.property(ints, a => R.natSum(R.boxColl(a.slice())) === a.reduce((x, y) => x + y, 0n)));

// A value with its records' fields in order and its arrays sorted, which
// is what compare's 0 means: records are equal field by field, and arrays
// are compared as bags.
function canon(v) {
  if (Array.isArray(v)) return ['array', ...v.map(canon).map(x => JSON.stringify(x, big)).sort()];
  if (v !== null && typeof v === 'object') return ['record', ...Object.keys(v).sort().map(k => [k, canon(v[k])])];
  return typeof v === 'bigint' ? v + 'n' : v;
}
function big(_, x) {
  return typeof x === 'bigint' ? x + 'n' : x;
}

console.log(`\n${checks + failures} properties, ${numRuns} runs each: ${failures} failures`);
process.exit(failures ? 1 : 0);

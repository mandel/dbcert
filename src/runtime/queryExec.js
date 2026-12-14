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

/** Copyright 2019 : Jerome Simeon */

/* Integers.  Q*cert v2.1.1 boxed them as { $nat: n }; Q*cert master
 * represents them as JavaScript BigInt.  dbcert keeps { $nat: n } as its
 * external encoding, the one its databases and results use, and converts
 * at this boundary.  An integer result that a JSON number cannot hold
 * exactly is an error, not a silently rounded value. */
function natIn(v) {
    if (v === null || typeof v !== 'object') return v;
    if (Array.isArray(v)) return v.map(natIn);
    const keys = Object.keys(v);
    if (keys.length === 1 && keys[0] === '$nat') return BigInt(v['$nat']);
    const output = {};
    for (const k of keys) output[k] = natIn(v[k]);
    return output;
}
function natOut(v) {
    if (typeof v === 'bigint') {
        if (v > BigInt(Number.MAX_SAFE_INTEGER) || v < BigInt(Number.MIN_SAFE_INTEGER)) {
            throw new RangeError('dbcert: integer result ' + v + ' does not fit in a JSON number');
        }
        return { '$nat': Number(v) };
    }
    if (v === null || typeof v !== 'object') return v;
    if (Array.isArray(v)) return v.map(natOut);
    const output = {};
    for (const k in v) output[k] = natOut(v[k]);
    return output;
}

function inputRow(tableName,row) {
    const output = {};
    for (column in row) {
        // SQL NULL is null (or undefined, which JSON cannot carry); 0, ""
        // and false are values, so this must not be a truthiness test.
        const value = row[column];
        output[tableName + '.' + column] =
            (value === null || value === undefined) ? { '$right' : null } : { '$left' : natIn(value) };
    }
    return output;
}
function inputTable(tableName, table) {
    const outputTable = table.map(r => { return inputRow(tableName,r); });
    return { '$coll' : outputTable, '$length' : outputTable.length };
}
function inputDB(db) {
    const output = {};
    for (tableName in db) {
        output[tableName] = inputTable(tableName, db[tableName]);
    }
    return output;
}
function outputRow(row) {
    const output = {};
    for (column in row) {
        // XXX Funky column name thing
        let newColumn;
        try {
            newColumn = column.split('_').pop();
        } catch(err) {
            newColumn = column;
        }
        output[newColumn] = natOut(
            Object.prototype.hasOwnProperty.call(row[column],'$left')
            ? row[column]['$left'] : row[column]['$right']);
    }
    return output;
}
function outputTable(table) {
    const outputTable = [];
    for (let i = 0; i < table.$length; i++) {
        outputTable.push(outputRow(table.$coll[i]))
    }
    return outputTable;
}

function queryExec(query, db) {
    return outputTable(query(inputDB(db)));
}

module.exports = { queryExec, inputDB, inputTable, outputTable };

/*
var db = { employees : [
    { name: "John",
      age: { $nat: 32 } },
    { name: "Jim",
      age: { $nat: 32 } },
    { name: null,
      age: { $nat: 32 } }
]};
*/
//console.log(JSON.stringify(db));
//console.log(JSON.stringify(inputDB(db)));


// The command line runner, for Node.js:
//   node dbcertRun.js <query compiled with dbcert -link or -esm> <database.json>
// It prints the result as JSON.  The marshalling it relies on is the ES
// module runtime/queryExec.mjs, which has no Node.js dependency; this file
// is the only part that reads files.

const fs = require('fs');
const path = require('path');
const url = require('url');
const args = process.argv.slice(2);

// dbcert -link writes CommonJS (.js), dbcert -esm an ES module (.mjs).
function loadCompiled(file) {
    if (file.endsWith('.mjs')) {
        return import(url.pathToFileURL(file).href).then(m => m.query);
    }
    return Promise.resolve(require(file).query);
}

if (args[0] && args[1]) {
    const db = JSON.parse(fs.readFileSync(path.resolve(args[1]),'utf8'));
    Promise.all([loadCompiled(path.resolve(args[0])),
                 import('./runtime/queryExec.mjs')])
        .then(([query, { queryExec }]) => {
            console.log(JSON.stringify(queryExec(query,db)));
        });
} else {
    throw new Error('Missing compiled SQL argument or Database');
}

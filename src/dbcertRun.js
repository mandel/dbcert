// The command line runner, for Node.js:
//   node dbcertRun.js <query compiled with dbcert -link> <database.json>
// It prints the result as JSON.  The marshalling it relies on is the ES
// module runtime/queryExec.mjs, which has no Node.js dependency; this file
// is the only part that reads files.

const fs = require('fs');
const path = require('path');
const args = process.argv.slice(2);

if (args[0] && args[1]) {
    const query = require(path.resolve(args[0])).query;
    const db = JSON.parse(fs.readFileSync(path.resolve(args[1]),'utf8'));
    import('./runtime/queryExec.mjs').then(({ queryExec }) => {
        console.log(JSON.stringify(queryExec(query,db)));
    });
} else {
    throw new Error('Missing compiled SQL argument or Database');
}

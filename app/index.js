// Demo app: uses lodash.template & minimist so Contextual Analysis has something to find.
const _ = require('lodash');
const minimist = require('minimist');
const args = minimist(process.argv.slice(2));
console.log(_.template('Hello <%= name %>')({ name: args.name || 'Xray' }));

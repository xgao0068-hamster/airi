'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const engine = require('./index.js');

function readPackage(file) {
  const data = JSON.parse(fs.readFileSync(file, 'utf8'));
  assert.ok(data.骨骼包 && data.动作集 && data.图片, 'Expected an assembled, single-file action pack');
  return { pack: data.骨骼包, set: data.动作集 };
}

module.exports = { engine, readPackage, engineDirectory: __dirname };

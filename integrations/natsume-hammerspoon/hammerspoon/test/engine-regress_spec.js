'use strict';

const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { test } = require('node:test');

const core = path.resolve(__dirname, '../../engine/core');

function fixture(t) {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'natsume-test-engine-'));
  t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
  return path.join(directory, 'resource.json');
}

test('the fork WASM loader reads an assembled pack from a separate asset tree', (t) => {
  const file = fixture(t);
  fs.writeFileSync(file, JSON.stringify({ 骨骼包: { 每点像素: 2 }, 动作集: {}, 图片: {} }));
  const { engine, readPackage } = require(path.join(core, 'wasm/art-test-engine.cjs'));
  assert.equal(engine.引擎, 'rust-wasm');
  assert.equal(typeof engine.Model, 'function');
  assert.deepEqual(readPackage(file), { pack: { 每点像素: 2 }, set: {} });
});

test('the regression script reaches the golden resource hash check under the fork package', (t) => {
  const file = fixture(t);
  fs.writeFileSync(file, '{}');
  const result = spawnSync('zsh', [path.join(core, 'compare/regress.sh'), file], { encoding: 'utf8' });
  assert.ifError(result.error);
  assert.equal(result.status, 2, result.stdout + result.stderr);
  assert.match(result.stdout, /资源不是录标准时那份（sha256 [0-9a-f]{64}，标准是 [0-9a-f]{64}）/);
});

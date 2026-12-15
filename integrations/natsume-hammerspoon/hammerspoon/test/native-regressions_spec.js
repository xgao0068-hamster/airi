'use strict';

const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { test } = require('node:test');
const hammerspoonJson = require('../plugins/natsume/hammerspoon-json.cjs');
const readSitReady = require('../../engine/renderer/tools/sit-ready.cjs');

test('Hammerspoon JSON ignores extension output and preserves null', (t) => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'natsume-test-hs-'));
  t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
  const hs = path.join(directory, 'hs');
  fs.writeFileSync(hs, `#!/bin/sh
[ "$1" = "-c" ] || exit 2
case "$2" in *NATSUME_TEST_JSON:*) ;; *) exit 2 ;; esac
printf '%s\\n' '-- Loading extension: window' '[1,2]'
case "$2" in
  *malformed*) printf '%s\\n' 'NATSUME_TEST_JSON:bad' ;;
  *null*) printf '%s\\n' 'NATSUME_TEST_JSON:null' ;;
  *bounds*) printf '%s\\n' 'NATSUME_TEST_JSON:[148,177]' ;;
esac
`, { mode: 0o755 });
  assert.deepEqual(hammerspoonJson(hs, 'return bounds'), [148, 177]);
  assert.equal(hammerspoonJson(hs, 'return "null"'), null);
  assert.throws(() => hammerspoonJson(hs, 'return malformed'), SyntaxError);
  assert.throws(() => hammerspoonJson(hs, 'return missing'), /got 0/);
});

test('sit ready supplies finite scaled window growth and a seat for the flush probe', () => {
  const seat = { bottom: 51, visible: true };
  assert.deepEqual(readSitReady({ reachDown: 45.5, seat }, 1.5, true), { extension: 69, seat });
  assert.equal(readSitReady({ reachDown: 45.5 }, 2, false).extension, 91);
  assert.throws(() => readSitReady({ seat }, 1.5, true), /reachDown/);
  assert.throws(() => readSitReady({ reachDown: 45.5 }, 1.5, true), /seat\.bottom/);
});

test('windowseat exits 77 when its native prerequisites are absent', (t) => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'natsume-test-seat-'));
  t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
  const entry = path.join(__dirname, '../plugins/natsume/windowseat_native_spec.js');
  const env = { ...process.env, NATSUME_PACK: path.join(directory, 'missing.json') };
  delete env.ZHIMO_WHITEBOX;
  const mockMac = `
    const assert = require('node:assert/strict');
    const fs = require('node:fs');
    const childProcess = require('node:child_process');
    const [entry, session, renderer] = process.argv.slice(1);
    Object.defineProperty(process, 'platform', { value: 'darwin' });
    childProcess.spawnSync = (command, args) => {
      assert.equal(command, '/bin/launchctl');
      assert.deepEqual(args, ['print', 'gui/' + process.getuid()]);
      return { status: Number(session) };
    };
    const existsSync = fs.existsSync;
    fs.existsSync = file => file.endsWith('/natsume-render') ? renderer === 'present' : existsSync(file);
    require(entry);
  `;
  for (const [session, renderer, reason] of [
    ['1', 'absent', /没有 macOS 图形登录会话/],
    ['0', 'absent', /尚未构建原生渲染器/],
    ['0', 'present', /缺少已组装的动作包/],
  ]) {
    const result = spawnSync(process.execPath, ['-e', mockMac, '--', entry, session, renderer], { env, encoding: 'utf8' });
    assert.ifError(result.error);
    assert.equal(result.status, 77, result.stdout + result.stderr);
    assert.match(result.stdout, reason);
  }
});

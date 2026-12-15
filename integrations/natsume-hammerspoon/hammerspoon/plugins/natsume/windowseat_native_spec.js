// 实机回归：贴顶时原生人物面板被 macOS 下推，画布仍须按座板的屏幕位置绘制。
'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { nativeRenderer, nativePack } = require('./native-prerequisites.cjs');

const binary = nativeRenderer();
const pack = nativePack();
const probe = path.resolve(path.dirname(binary), '../../tools/sit-edge-bridge.cjs');
const result = spawnSync(process.execPath, [probe, pack, '--flush'], { stdio: 'inherit' });
if (result.error) throw result.error;
assert.equal(result.status, 0, '原生贴顶坐席回归失败');

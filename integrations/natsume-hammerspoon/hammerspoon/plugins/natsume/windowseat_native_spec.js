// 实机回归：贴顶时原生人物面板被 macOS 下推，画布仍须按座板的屏幕位置绘制。
'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

function run() {
  // 白盒模式（.github/ci/白盒.sh，PRO-446）：下面会起渲染器探针、连窗口服务器，一律不进
  if (process.env.ZHIMO_WHITEBOX) {
    console.log('  跳过实机：白盒模式');
    process.exit(77);
  }

  if (process.platform !== 'darwin') {
    console.log('  跳过：贴顶原生验收需要 macOS 窗口服务器');
    return;
  }

  const graphicalSession = spawnSync('/bin/launchctl', ['print', `gui/${process.getuid()}`], { stdio: 'ignore' });
  if (graphicalSession.status !== 0) {
    console.log('  跳过：当前没有 macOS 图形登录会话');
    return;
  }

  const app = path.resolve(__dirname, '../../..');
  const renderer = path.join(app, 'engine/renderer');
  const binary = path.join(renderer, 'target/release/natsume-render');
  if (!fs.existsSync(binary)) {
    console.log('  跳过：本机尚未构建原生渲染器');
    return;
  }

  const pack = require('./installed-pack.cjs')();
  if (!pack) {
    console.log('  跳过：本机缺少动作包');
    return;
  }
  const probe = path.join(renderer, 'tools/sit-edge-bridge.cjs');
  const result = spawnSync(process.execPath, [probe, pack, '--flush'], { stdio: 'inherit' });
  if (result.error) throw result.error;
  assert.equal(result.status, 0, '原生贴顶坐席回归失败');
}

run();

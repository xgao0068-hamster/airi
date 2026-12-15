'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const installedPack = require('./installed-pack.cjs');

function skipNative(reason) {
  console.log('  跳过实机：' + reason);
  process.exit(77);
}

function nativeRenderer() {
  if (process.env.ZHIMO_WHITEBOX === '1') skipNative('白盒模式');
  if (process.platform !== 'darwin') skipNative('需要 macOS 窗口服务器');
  const session = spawnSync('/bin/launchctl', ['print', 'gui/' + process.getuid()], { stdio: 'ignore' });
  if (session.error) throw session.error;
  if (session.status !== 0) skipNative('当前没有 macOS 图形登录会话');
  const binary = path.resolve(__dirname, '../../../engine/renderer/target/release/natsume-render');
  if (!fs.existsSync(binary)) skipNative('本机尚未构建原生渲染器');
  return binary;
}

function nativePack() {
  const file = installedPack({ optional: true });
  if (!file) skipNative('本机缺少已组装的动作包');
  return file;
}

module.exports = { nativeRenderer, nativePack, skipNative };

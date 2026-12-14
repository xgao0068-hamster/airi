// 预载换引擎：不改脚本，让 require(…/hammerspoon/plugins/动作引擎[/index.js]) 拿到 WASM 包。
//   node -r <本文件> 你的检查脚本.cjs
// 环境变量 NATSUME_ENGINE=js 时不换（照旧用 JS 引擎），方便同一个脚本两边各跑一次比结果；
// NATSUME_ENGINE=<目录> 时换成那个目录下的 index.js（比如另一份 JS 引擎）。
'use strict';
const Module = require('module'), path = require('path');
const want = process.env.NATSUME_ENGINE || 'wasm';
const target = want === 'wasm' ? path.join(__dirname, 'index.js') : want === 'js' ? null : path.join(path.resolve(want), 'index.js');
if (target) {
  const orig = Module._resolveFilename;
  const engine = /[\\/]hammerspoon[\\/]plugins[\\/]动作引擎[\\/]index\.js$/;
  Module._resolveFilename = function (request, parent, ...rest) {
    const r = orig.call(this, request, parent, ...rest);
    return engine.test(r) ? target : r;
  };
}

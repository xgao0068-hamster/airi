// 打包：工具层 JS + appearance.js（嵌 natsume_core.wasm 的 base64）→ natsume-engine.js（一个文件，网页应用 <script> 和 Node require 都能用）
// 用法：node bundle.cjs <natsume_core.wasm> [输出=natsume-engine.js]（一般由 build.sh 调）
'use strict';
const fs = require('fs'), path = require('path');
const H = __dirname;
const [wasmPath, outArg] = process.argv.slice(2);
if (!wasmPath) { console.error('用法：node bundle.cjs <natsume_core.wasm> [输出]'); process.exit(2); }
// 次序：工具层按原 order.json 的相对次序；外观（Model / Player / Runtime）放在取消接续后面、挂载 / 宿主前面
// 宿主（HostEngine / installHost）在 appearance.js 里接 Rust（play/host.rs），不再打 JS 的 宿主.js
const 次序 = ['数学', '投影蒙皮', '仿射接续', '格式', '资源', '参数', '取消接续', 'GPU缓存', '渲染', '约束', '诊断', '可见性', '挂载', '外观'];
const 文件名 = { 数学: 'math', 投影蒙皮: 'projection-skinning', 仿射接续: 'affine-continuation', 格式: 'format', 资源: 'assets', 参数: 'params', 取消接续: 'cancel-continuation', GPU缓存: 'gpu-cache', 渲染: 'render', 约束: 'constraints', 诊断: 'diagnostics', 可见性: 'visibility', 挂载: 'mount' };   // 打进 natsume-engine.js 的段名不变，只是文件名改英文了
const wasm = fs.readFileSync(wasmPath);
const parts = [];
parts.push('/* 夏目动作引擎（Rust 编 WASM + JS 工具层）。生成文件，别手改：改 core/src/ 或 core/wasm/toolkit/、appearance.js，再跑 core/wasm/build.sh */');
// twgl 是 UMD：不让它认 Node 的 module（否则不挂到全局），统一挂 globalThis.twgl
parts.push('(function(module,exports,define){\n' + fs.readFileSync(path.join(H, 'toolkit/third-party/twgl.min.js'), 'utf8') + '\n}).call(globalThis);');
for (const n of 次序) {
  const f = n === '外观' ? path.join(H, 'appearance.js') : path.join(H, 'toolkit', 文件名[n] + '.js');
  let s = fs.readFileSync(f, 'utf8');
  if (n === '外观') {
    if (!s.includes("'__WASM_BASE64__'")) throw Error('appearance.js 里找不到 __WASM_BASE64__');
    s = s.replace("'__WASM_BASE64__'", "'" + wasm.toString('base64') + "'");
  }
  parts.push('// ---- ' + n + ' ----\n' + s);
}
parts.push("if(typeof module==='object'&&module.exports)module.exports=globalThis.NatsumeMotion;");
const out = outArg || path.join(H, 'natsume-engine.js');
fs.writeFileSync(out, parts.join('\n'));
console.log('已写', path.relative(process.cwd(), out), (fs.statSync(out).size / 1024).toFixed(0) + ' KB（wasm ' + (wasm.length / 1024).toFixed(0) + ' KB）');

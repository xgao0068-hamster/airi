// wasm 基准：Node 里加载 natsume_core.wasm（美术包用的那套 nmw_* 接口），量装包时间、wasm 线性内存、待机段每帧耗时（中位 / p99）。
// 每帧 = nmw_sample（求姿态）+ nmw_drawables（求绘制项，复用刚交出去的姿态），和美术预览页每帧走的路一样。
// 编：cargo rustc --lib --release --target wasm32-unknown-unknown --crate-type cdylib（不带 --cfg nmw_js_events，没有导入函数）
// 用法：node wasm-benchmark.js <资源.json> <natsume_core.wasm> [帧数=900]
//   装包按 appearance.js loadModel 的分段喂法：头、每个槽的附件表、每段动画分开（峰值内存小）
'use strict';
const fs = require('fs');
const [res, wasmPath, framesArg] = process.argv.slice(2);
if (!res || !wasmPath) { console.error('用法：node wasm-benchmark.js <资源.json> <natsume_core.wasm> [帧数=900]'); process.exit(2); }
const X = new WebAssembly.Instance(new WebAssembly.Module(fs.readFileSync(wasmPath)), {}).exports;
const enc = new TextEncoder(), dec = new TextDecoder();
const mem = () => new Uint8Array(X.memory.buffer);
// 各段写进输入区，返回 [指针, 长度, …]（同 appearance.js args）
const args = (...parts) => {
  const bs = parts.map(p => typeof p === 'string' ? enc.encode(p) : p);
  const base = X.nmw_in(bs.reduce((n, b) => n + b.length, 0)), m = mem(), out = [];
  let at = base;
  for (const b of bs) { m.set(b, at); out.push(at, b.length); at += b.length; }
  return out;
};
const outText = () => { const p = X.nmw_out_ptr(), n = X.nmw_out_len(); return dec.decode(mem().subarray(p, p + n)); };
const check = rc => { if (rc !== 0) throw Error(outText()); };
const raw = JSON.parse(fs.readFileSync(res, 'utf8'));
const {附件, 动画, ...head} = raw.骨骼包;
let inputMB = 0;
const size = s => { inputMB = Math.max(inputMB, s.length / 1048576); return s; };
const t0 = performance.now();
const b = X.nmw_builder(...args(size(JSON.stringify(head))));
if (!b) throw Error('装包失败：' + outText());
for (const {名: slot} of head.插槽) if (附件[slot] !== undefined) check(X.nmw_builder_slot(b, ...args(slot, size(JSON.stringify(附件[slot])))));
for (const [name, a] of Object.entries(动画)) check(X.nmw_builder_animation(b, ...args(name, size(JSON.stringify(a)))));
const h = X.nmw_builder_finish(b);
if (!h) throw Error('装包失败：' + outText());
const loadMs = performance.now() - t0;
const CLIP = '姿势.候命.停住', ms = 动画[CLIP]?.毫秒;
if (!动画[CLIP]) throw Error('包里没有 ' + CLIP);
const len = Number.isFinite(ms) && ms > 0 ? ms : 4000;
const frame = t => {
  const [np, nl, fp, fl] = args(CLIP, '{}');
  check(X.nmw_sample(h, np, nl, t, fp, fl, 0));
  // 姿态编号在输出区第 32 字节（f64，见 appearance.js readPose）；JS 没改过姿态就按编号直接求绘制项
  const id = new DataView(X.memory.buffer, X.nmw_out_ptr()).getFloat64(32, true);
  check(X.nmw_drawables(h, id, 0, 0, 0, 0));
};
const N = +(framesArg || 900), times = [];
for (let k = 0; k < 90; k++) frame((k * 1000 / 30) % len);
for (let k = 0; k < N; k++) { const a = performance.now(); frame((k * 1000 / 30) % len); times.push(performance.now() - a); }
times.sort((a, b2) => a - b2);
console.log(JSON.stringify({wasm字节: fs.statSync(wasmPath).size, 最大一块输入_MB: +inputMB.toFixed(1), 装包毫秒: Math.round(loadMs),
  wasm线性内存_MB: +(X.memory.buffer.byteLength / 1048576).toFixed(1), 待机每帧中位毫秒: +times[N >> 1].toFixed(4), p99毫秒: +times[Math.floor(N * 0.99)].toFixed(4)}));

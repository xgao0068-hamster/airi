// 11-12 已退役：JS 参考引擎已删，ENGINE_DIR 的 index.js 现在转接到 WASM 包（也是 Rust），这里再比 JS 和 Rust 没有意义；以后只用 compare/regress.sh 和标准结果比。
// JS 动作引擎（只读）参考导出：任务清单 + 每帧规范化哈希；单帧字节流导出；计时。规格见 ../compare-readme.md。
// 用法：
//   node reference.js tasks  <资源.json> <输出.json>                 —— 只写任务清单（check verify 读）
//   node reference.js stream <资源.json> <分片号> <分片数> [步长倍数表.json] —— 把每帧规范化字节流写到 stdout（check verify 边读边比）
//   node reference.js hash  <资源.json> <输出.json> [分片号 分片数]   —— 生成任务并算哈希（可分片并行，再用 merge 合并）
//   node reference.js merge <输出.json> <分片1.json> <分片2.json> ...
//   node reference.js dump  <资源.json> <任务.json> <t> <输出前缀>    —— 写 <前缀>.draw.bin / <前缀>.pose.bin
//   node reference.js bench <资源.json> [轮数]
'use strict';
const fs = require('fs'), path = require('path');
const ENGINE = process.env.NATSUME_ENGINE || path.resolve(__dirname, '../../../hammerspoon/plugins/动作引擎/index.js');
const STEP = 17;

// ---------------- 规范化编码 ----------------
const T = {ABSENT: 0, NULL: 1, STR: 2, F64: 3, F32A: 4, U16A: 5, BOOL: 6, F64A: 7, JSON: 8, ERR: 9};
const enc = new TextEncoder();
class Canon {
  constructor() { this.buf = new Uint8Array(1 << 22); this.view = new DataView(this.buf.buffer); this.n = 0; }
  clear() { this.n = 0; }
  need(k) {
    if (this.n + k <= this.buf.length) return;
    let size = this.buf.length; while (size < this.n + k) size *= 2;
    const b = new Uint8Array(size); b.set(this.buf.subarray(0, this.n)); this.buf = b; this.view = new DataView(b.buffer);
  }
  byte(x) { this.need(1); this.buf[this.n++] = x; }
  u32(x) { this.need(4); this.view.setUint32(this.n, x, true); this.n += 4; }
  bytes(b) { this.need(b.length); this.buf.set(b, this.n); this.n += b.length; }
  str(s, tag = T.STR) { const b = enc.encode(s); this.byte(tag); this.u32(b.length); this.bytes(b); }
  f64(x) { this.byte(T.F64); this.need(8); this.view.setFloat64(this.n, x, true); this.n += 8; }
  val(v) {
    if (v === undefined) return this.byte(T.ABSENT);
    if (v === null) return this.byte(T.NULL);
    if (typeof v === 'string') return this.str(v);
    if (typeof v === 'number') return this.f64(v);
    if (typeof v === 'boolean') { this.byte(T.BOOL); return this.byte(v ? 1 : 0); }
    if (v instanceof Float32Array) { this.byte(T.F32A); this.u32(v.length); return this.bytes(new Uint8Array(v.buffer, v.byteOffset, v.byteLength)); }
    if (v instanceof Uint16Array) { this.byte(T.U16A); this.u32(v.length); return this.bytes(new Uint8Array(v.buffer, v.byteOffset, v.byteLength)); }
    if (Array.isArray(v) && v.every(x => typeof x === 'number')) { this.byte(T.F64A); this.u32(v.length); for (const x of v) { this.need(8); this.view.setFloat64(this.n, x, true); this.n += 8; } return; }
    return this.str(JSON.stringify(v), T.JSON);
  }
  drawables(ds) {
    const F = ['slot', 'key', 'type', 'image', 'opacity', 'positions', 'uv', 'indices', 'uv2', 'depth', 'depthRange', 'shade', 'backImage', 'backUV', 'surface', 'occlusionIndices', 'dynamic', 'image2', 'blend'];
    this.u32(ds.length);
    for (const d of ds) for (const f of F) this.val(d[f]);
  }
  pose(model, p) {
    this.str(p.name); this.f64(p.t);
    this.u32(model.order.length);
    for (const n of model.order) { const l = p.local[n]; this.val(p.world[n]); this.f64(l.x); this.f64(l.y); this.f64(l.rotation); this.val(l.scale); }
    this.u32(model.pack.插槽.length);
    for (const s of model.pack.插槽) { const st = p.slots[s.名]; this.val(st.attachment ?? null); this.f64(st.opacity); this.val(st.blend); }
    this.u32(p.order.length); for (const n of p.order) this.str(n);
    this.f64(p.position);
    for (const k of ['expression', 'blink', 'mouth']) this.val(p.face?.[k]);
    this.u32(p.missing.length); for (const m of p.missing) this.str(String(m));
    this.u32(p.fallbacks.length); for (const f of p.fallbacks) { this.str(f.slot); this.str(f.expression); this.str(f.role); this.str(f.to); }
  }
  hash() {
    let a = 0x811c9dc5, b = 0x050c5d1f;
    const u = this.buf, n = this.n;
    for (let i = 0; i < n; i++) { const x = u[i]; a = Math.imul(a ^ x, 0x01000193); b = Math.imul(b ^ x, 0x01000193); }
    return (a >>> 0).toString(16).padStart(8, '0') + (b >>> 0).toString(16).padStart(8, '0') + ':' + n;
  }
}

// ---------------- 载入 ----------------
function load(res) {
  const E = require(ENGINE);
  const cfg = E.unpackHostConfig({清单: JSON.parse(fs.readFileSync(res, 'utf8'))});
  const model = new E.Model(cfg.清单);
  return {E, cfg, model, pack: cfg.清单, set: cfg.动作集};
}
const times = ms => { const out = []; for (let k = 0; k * STEP <= ms; k++) out.push(k * STEP); if (out.at(-1) !== ms) out.push(ms); return out; };

// 内部段：JSON 形式里 源段 写段名字符串或嵌套对象；物化时换成包内段对象
function materialize(pack, j) {
  if (!j) return null;
  const out = {...j};
  for (const k of ['源采样', '反向采样']) if (j[k]) out[k] = {...j[k], 源段: typeof j[k].源段 === 'string' ? pack.动画[j[k].源段] : materialize(pack, j[k].源段)};
  return out;
}

function buildTasks(ctx) {
  const {E, pack, model, set} = ctx, tasks = [];
  const names = Object.keys(pack.动画);
  for (const seg of names) tasks.push({seg, face: {}});
  const loops = names.filter(n => pack.动画[n].循环);
  const exprs = Object.keys(pack.五官?.表情 || {}), mouths = Object.keys(pack.五官?.口型 || {});
  for (const seg of loops) {
    for (const expression of exprs) for (const blink of ['open', 'half', 'closed']) tasks.push({seg, face: {expression, blink}});
    for (const mouth of mouths) tasks.push({seg, face: {mouth}});
    for (const face of [{visible: false}, {expression: '不存在的表情'}, {blink: '不存在'}, {mouth: '不存在'}, {expression: 'smile', followEvents: false, blink: 'closed', mouth: '张开'}]) tasks.push({seg, face});
  }
  // 参数覆盖（电子钟 / 电池）：只对 overrides 非空的段
  const values = set.参数绑定?.电子钟?.测试值 || ['12:34'];
  for (const seg of names) {
    const ps = new E.ParameterState(set); if (!Object.keys(ps.overrides(seg)).length) continue;
    for (const v of values) for (const 电量 of ['绿', '红']) tasks.push({seg, face: {}, params: {电子钟: v, 电量}});
  }
  // 内部段：源采样 / 反向采样 / 嵌套 / 继承表情 / 起始姿态
  const picks = [...new Set([names[0], names[1], names[2], '姿势.候命.停住', '走.右.循环', names.find(n => n.startsWith('动作.')), names.at(-1)].filter(Boolean))];
  for (const seg of picks) {
    const a = pack.动画[seg], ms = a.毫秒;
    const rev = {毫秒: ms, 反向采样: {源名: seg, 源段: seg, 截至: ms}};
    tasks.push({seg: '内部.源采样.' + seg, face: {}, internal: {毫秒: Math.round(ms / 2), 源采样: {源名: seg, 源段: seg, 起点: ms * 0.25, 倍率: 1.5, 方向: 1, 内部源: false}, 事件: []}});
    tasks.push({seg: '内部.反向采样.' + seg, face: {}, internal: rev});
    tasks.push({seg: '内部.嵌套.' + seg, face: {expression: 'happy'}, internal: {毫秒: Math.round(ms / 2), 源采样: {源名: seg, 源段: rev, 起点: 0, 倍率: 2, 方向: -1, 内部源: true}, 事件: []}});
    tasks.push({seg: '内部.继承表情.' + seg, face: {}, internal: {...JSON.parse(JSON.stringify(a)), 继承表情: 'smile', 事件: []}});
    const start = JSON.parse(JSON.stringify(model.sample(names[0], 100, {})));
    for (const face of [{}, {expression: 'smile'}]) tasks.push({seg: '内部.起始姿态.' + seg, face, internal: {...JSON.parse(JSON.stringify(a)), 起始姿态: start, 起始输入五官: {}}});
  }
  return tasks;
}

function frameFace(ctx, task) {
  if (!task.params) return task.face;
  const ps = new ctx.E.ParameterState(ctx.set); ps.update(task.params);
  const over = ps.overrides(task.seg);
  return Object.keys(over).length ? {...task.face, slotOverrides: {...(task.face.slotOverrides || {}), ...over}} : task.face;
}
function runFrame(ctx, task, clip, face, t, c) {
  const name = task.internal ? task.seg : task.seg;
  let pose, ds;
  c.clear();
  try { pose = ctx.model.sample(name, t, face, clip); } catch (e) { c.str('ERR:' + e.message, T.ERR); const h = c.hash(); return [h, h]; }
  c.pose(ctx.model, pose); const ph = c.hash();
  c.clear();
  try { ds = ctx.model.drawables(pose, null); c.drawables(ds); } catch (e) { c.clear(); c.u32(0xffffffff); c.str('ERR:' + e.message, T.ERR); }
  return [c.hash(), ph];
}

// 写 fd 1，管道满时重试（不碰 process.stdout，免得被设成非阻塞）
function writeAll(buf) {
  let off = 0;
  while (off < buf.length) {
    try { off += fs.writeSync(1, buf, off, buf.length - off); }
    catch (e) { if (e.code !== 'EAGAIN') throw e; }
  }
}
const [mode, ...args] = process.argv.slice(2);
if (mode === 'tasks') {
  const [res, out] = args;
  const ctx = load(res), tasks = buildTasks(ctx);
  fs.writeFileSync(out, JSON.stringify({engine: ENGINE, node: process.version, step: STEP, tasks}));
  console.log('任务', tasks.length);
} else if (mode === 'stream') {
  const [res, shard, nshard] = args;
  const ctx = load(res), tasks = buildTasks(ctx), c = new Canon(), S = +shard, N = +nshard;
  const head = Buffer.alloc(16), hv = new DataView(head.buffer), len = Buffer.alloc(4);
  for (let i = 0; i < tasks.length; i++) {
    if (i % N !== S) continue;
    const task = tasks[i], clip = materialize(ctx.pack, task.internal), face = frameFace(ctx, task);
    const ms = clip ? clip.毫秒 : ctx.pack.动画[task.seg].毫秒;
    for (const t of times(ms)) {
      hv.setUint32(0, i, true); hv.setFloat64(4, t, true); writeAll(head.subarray(0, 12));
      let pose = null;
      c.clear();
      try { pose = ctx.model.sample(task.seg, t, face, clip); c.pose(ctx.model, pose); } catch (e) { c.str('ERR:' + e.message, T.ERR); }
      len.writeUInt32LE(c.n); writeAll(len); writeAll(Buffer.from(c.buf.buffer, 0, c.n));
      c.clear();
      if (pose) { try { c.drawables(ctx.model.drawables(pose, null)); } catch (e) { c.clear(); c.u32(0xffffffff); c.str('ERR:' + e.message, T.ERR); } } else { c.u32(0xffffffff); c.str('ERR:无姿态', T.ERR); }
      len.writeUInt32LE(c.n); writeAll(len); writeAll(Buffer.from(c.buf.buffer, 0, c.n));
    }
  }
  hv.setUint32(0, 0xffffffff, true); writeAll(head.subarray(0, 12));
} else if (mode === 'hash') {
  const [res, out, shard = '0', nshard = '1'] = args;
  const ctx = load(res), tasks = buildTasks(ctx), c = new Canon(), S = +shard, N = +nshard;
  const started = Date.now();
  for (let i = 0; i < tasks.length; i++) {
    if (i % N !== S) continue;
    const task = tasks[i], clip = materialize(ctx.pack, task.internal), face = frameFace(ctx, task);
    const ms = clip ? clip.毫秒 : ctx.pack.动画[task.seg].毫秒;
    task.hashes = times(ms).map(t => runFrame(ctx, task, clip, face, t, c));
  }
  fs.writeFileSync(out, JSON.stringify({engine: ENGINE, node: process.version, step: STEP, shard: S, shards: N, ms: Date.now() - started, tasks: tasks.map((t, i) => i % N === S ? t : null)}));
  console.log('分片', S, '/', N, '任务', tasks.filter((_, i) => i % N === S).length, '用时', ((Date.now() - started) / 1000).toFixed(1), '秒');
} else if (mode === 'merge') {
  const [out, ...parts] = args, all = parts.map(p => JSON.parse(fs.readFileSync(p, 'utf8')));
  const tasks = all[0].tasks.map((_, i) => all.find(p => p.tasks[i])?.tasks[i]);
  if (tasks.some(t => !t)) throw Error('分片缺任务');
  fs.writeFileSync(out, JSON.stringify({engine: all[0].engine, node: all[0].node, step: STEP, ms: Math.max(...all.map(p => p.ms)), tasks}));
  console.log('合并任务', tasks.length, '帧', tasks.reduce((s, t) => s + t.hashes.length, 0));
} else if (mode === 'dump') {
  const [res, taskJson, t, prefix] = args;
  const ctx = load(res), task = JSON.parse(fs.readFileSync(taskJson, 'utf8')), clip = materialize(ctx.pack, task.internal), face = frameFace(ctx, task), c = new Canon();
  const name = task.seg;
  let pose;
  try { pose = ctx.model.sample(name, +t, face, clip); c.pose(ctx.model, pose); } catch (e) { c.str('ERR:' + e.message, T.ERR); }
  fs.writeFileSync(prefix + '.pose.bin', c.buf.subarray(0, c.n)); c.clear();
  try { c.drawables(ctx.model.drawables(pose, null)); } catch (e) { c.clear(); c.u32(0xffffffff); c.str('ERR:' + e.message, T.ERR); }
  fs.writeFileSync(prefix + '.draw.bin', c.buf.subarray(0, c.n));
} else if (mode === 'bench') {
  const [res, rounds = '3'] = args;
  const ctx = load(res), names = Object.keys(ctx.pack.动画), now = () => Number(process.hrtime.bigint()) / 1e6;
  const run = (list, R) => { let ms = 0, frames = 0; for (let r = 0; r < R; r++) for (const n of list) for (const t of times(ctx.pack.动画[n].毫秒)) { const a = now(); ctx.model.drawables(ctx.model.sample(n, t, {}), null); ms += now() - a; frames++; } return [ms / frames, frames]; };
  run(names, 1); // 预热
  const [all, fa] = run(names, +rounds);
  run(['姿势.候命.停住'], 3);
  const [idle, fi] = run(['姿势.候命.停住'], 20 * +rounds);
  console.log(JSON.stringify({node: process.version, 全部140段每帧毫秒: +all.toFixed(4), 帧数: fa, 待机段每帧毫秒: +idle.toFixed(4), 待机帧数: fi}));
} else {
  console.error('用法见文件头'); process.exit(2);
}

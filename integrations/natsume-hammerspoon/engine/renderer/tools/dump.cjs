'use strict';
// 转储：用 JS 引擎（动作引擎/）从单入口骨骼包挑若干帧，把 model.drawables 的结果原样存下来，给 natsume-render 对照/播放用。
// 用法：node dump.cjs <输出目录> [挑帧=对照|播放]
//   对照：候命停住、走路循环、形变件、投影件（双面/亮度/遮挡索引/裁面）、躲屏幕边 clip、view.opacity/background 各挑几帧（自动扫描找）
//   播放：姿势.候命.停住 一整圈按 30 帧/秒（给窗口模式量 CPU）；环境变量 段=段名 可换段
// 输出（只放本机，不进仓库）：
//   <目录>/帧.json   {版本:1, 图:{包内路径:'图/xx.png'}, 帧:[{名, 段, t, view, bin, items:[{slot,key,type,image,opacity,image2?,blend?,backImage?,depthRange?,数组:{字段:[类型,字节偏移,元素数]}}]}]}
//   <目录>/帧/NNN.bin  这一帧所有类型数组按 4 字节对齐依次拼接（小端，f32 / u16）
//   <目录>/图/*.png    用到的图，从包里的 data URL 原样解出（字节不改）
//   每帧还带一条「帧描述」（同 mount.js drawExternal 发给原生渲染器的：name、t、clip、face），
//   用到的内部段按 mount.js serializeClip 的写法放在 帧.json 的 内部段 表里；natsume-render 核心对照 用它们经核心重算。
//   对照模式另加几帧「取消接续」场景，带内部段。
const fs = require('fs'), path = require('path'), crypto = require('crypto');
const 引擎目录 = process.env.ENGINE || path.resolve(__dirname, '../../../hammerspoon/plugins/动作引擎');
const 包路径 = process.env.PACK || path.resolve(__dirname, '../../../语音助手/美术工作区/outputs/桌面骨骼包/0.3.8/宿主入口.local.json');
const [, , 输出, 模式 = '对照'] = process.argv;
if (!输出) { console.error('用法：node dump.cjs <输出目录> [对照|播放]'); process.exit(2) }
const E = require(path.join(引擎目录, 'index.js'));
const W = JSON.parse(fs.readFileSync(包路径, 'utf8'));
const cfg = E.unpackHostConfig({ 清单: W });
const pack = cfg.清单, set = cfg.动作集, model = new E.Model(pack);
const 步 = 1000 / 30;

// 两种 view：宿主那样（118×141 点、zoom 1、dpr 3.5 = 2 倍屏 × CSS 缩放 1.75）和像素指纹那样（zoom 1.75、dpr 2）
const 宿主视图 = { width: 118, height: 141, zoom: 1, dpr: 3.5 };
const 指纹视图 = { width: 110 * 1.75, height: 138 * 1.75, zoom: 1.75, dpr: 2 };
function 视图(rt, 基) {
  // 照 mount.js viewOf：density、rootX/rootY 默认、运行约束（裁切→clip）
  const v = { ...基, ...rt.constraints(), density: pack.每点像素 };
  v.rootX = v.rootX ?? v.width / 2; v.rootY = v.rootY ?? v.height;
  if (v.裁切) { v.clip = v.裁切; delete v.裁切 }
  delete v.说明; delete v.支撑锚; delete v.宿主跟随锚; delete v.等待外部; delete v.空中准备毫秒; delete v.落地及理裙毫秒;
  return v;
}
function 到(名, t) {
  const rt = new E.Runtime(model, set, { onEvent: () => {} });
  rt.player.running = true; try { rt.setParameters({ 电子钟: '12:34' }) } catch (e) {}
  rt.playClip(名, {});
  let now = 0; while (now + 步 <= t) { rt.advance(步); now += 步 } if (t > now) rt.advance(t - now);
  return rt;
}
// 帧描述：照 mount.js drawExternal / externalClip / serializeClip
const 内部段 = [], 段号 = new WeakMap(), 包段 = new Map(Object.entries(pack.动画).map(([n, c]) => [c, n]));
function 序列化(v, seen = new Set()) {
  if (v === null || typeof v !== 'object') { if (typeof v === 'number' && !Number.isFinite(v)) return { $num: String(v) }; return v }
  const n = 包段.get(v); if (n !== undefined) return { $ref: n };
  if (ArrayBuffer.isView(v)) return { $typed: v.constructor.name, data: Array.from(v) };
  if (seen.has(v)) throw Error('内部段有环'); seen.add(v);
  const out = Array.isArray(v) ? v.map(x => 序列化(x, seen)) : Object.fromEntries(Object.keys(v).map(k => [k, 序列化(v[k], seen)]));
  seen.delete(v); return out;
}
function 描述(rt) {
  const p = rt.player, s = p.state, a = p.animation();
  let face = p.faceAt(a, s.t, p.faceElapsed, !!s.internalClip);
  const dyn = rt.overrides(); if (Object.keys(dyn).length) face = { ...face, slotOverrides: { ...(face.slotOverrides || {}), ...dyn } };
  let clip = null;
  if (s.internalClip) { clip = 段号.get(s.internalClip); if (!clip) { clip = 'c' + (内部段.length + 1); 段号.set(s.internalClip, clip); 内部段.push({ id: clip, clip: 序列化(s.internalClip) }) } }
  return JSON.parse(JSON.stringify({ name: s.name, t: Math.min(s.t, a.毫秒), clip, face }));
}
function 特征(items) {
  const f = new Set();
  for (const x of items) {
    if (x.image2) f.add('形变');
    if (x.projected) { f.add('投影'); if (x.backImage) f.add('双面'); if (x.shade) f.add('亮度'); if (x.occlusionIndices) f.add('遮挡索引'); if (x.dynamic) f.add('投影裁面') }
    else if (x.dynamic) f.add('裁面');
  }
  return f;
}
const 选 = [];
if (模式 === '播放') {
  const 段 = process.env.段 || '姿势.候命.停住', 长 = pack.动画[段].毫秒, n = Math.max(1, Math.round(长 / 步));
  const rt = new E.Runtime(model, set, { onEvent: () => {} }); rt.player.running = true; rt.playClip(段, { loop: true });
  for (let i = 0; i < n; i++) { const pose = rt.frame(); 选.push({ 名: 段 + '#' + i, 段, t: i * 步, view: 视图(rt, 宿主视图), items: model.drawables(pose, null), 描述: 描述(rt) }); rt.advance(步) }
} else {
  const 加 = (名, t, 基 = 宿主视图, 改 = {}) => { const rt = 到(名, t), items = model.drawables(rt.frame(), null); 选.push({ 名: 名 + '@' + Math.round(t) + (改.标 || ''), 段: 名, t, view: { ...视图(rt, 基), ...(改.view || {}) }, items, 描述: 描述(rt) }); return 特征(items) };
  const 长 = n => pack.动画[n].毫秒 || 0;
  for (const f of [0, 1 / 3, 2 / 3]) 加('姿势.候命.停住', 长('姿势.候命.停住') * f);
  加('姿势.候命.停住', 长('姿势.候命.停住') * 0.5, 指纹视图, { 标: '·指纹视图' });
  for (const f of [0, 0.25, 0.5, 0.75]) 加('走.右.循环', 长('走.右.循环') * f);
  加('走.左.循环', 长('走.左.循环') * 0.4);
  加('姿势.躲屏幕边左.停住', 长('姿势.躲屏幕边左.停住') * 0.5);
  加('姿势.躲屏幕边右.停住', 长('姿势.躲屏幕边右.停住') * 0.5);
  加('姿势.候命.停住', 0, 宿主视图, { 标: '·半透明底色', view: { opacity: 0.6, background: [0.1, 0.15, 0.2, 0.5] } });
  // 自动扫描：每段 6 个时刻，找每种特征的第一帧（再多挑一帧「全都有」的投影帧）
  const 要 = ['形变', '投影', '双面', '亮度', '遮挡索引', '投影裁面', '裁面'], 有 = new Set();
  const 名单 = Object.keys(pack.动画).sort();
  for (const 名 of 名单) {
    for (const f of [0.1, 0.3, 0.5, 0.7, 0.9]) {
      const t = 长(名) * f; let items;
      try { items = model.drawables(到(名, t).frame(), null) } catch (e) { continue }
      const s = 特征(items), 新 = 要.filter(k => s.has(k) && !有.has(k));
      if (新.length) { 加(名, t); for (const k of s) 有.add(k); console.error('挑', 名, Math.round(t), '新特征', 新.join('、'), '全部', [...s].join('、')) }
    }
    if (要.every(k => 有.has(k))) break;
  }
  console.error('没找到的特征：', 要.filter(k => !有.has(k)).join('、') || '无');
  // 取消接续场景：动作做到一半取消，过渡段是运行时生成的内部段
  for (const [动作, 到时, 取消毫秒, 之后] of [['挥手', 400, 300, [60, 150]], ['鞠躬', 700, 400, [100, 250]]]) {
    const rt = new E.Runtime(model, set, { onEvent: () => {} }); rt.player.running = true;
    try { rt.action(动作) } catch (e) { console.error('跳过', 动作, e.message); continue }
    for (let k = 0; k < 到时; k += 步) rt.advance(步);
    const r = rt.cancel(取消毫秒); let 已 = 0;
    for (const t of 之后) {
      while (已 < t) { rt.advance(步); 已 += 步 }
      const s = rt.player.state;
      if (!s.internalClip) { console.error('取消后不是内部段，跳过', 动作, t, r?.reason || ''); continue }
      选.push({ 名: '取消.' + 动作 + '+' + Math.round(已), 段: s.name, t: s.t, view: 视图(rt, 宿主视图), items: model.drawables(rt.frame(), null), 描述: 描述(rt) });
      console.error('挑 取消', 动作, Math.round(已), '内部段', s.name);
    }
  }
}
fs.mkdirSync(path.join(输出, '帧'), { recursive: true }); fs.mkdirSync(path.join(输出, '图'), { recursive: true });
const 图 = {}, 图源 = W.图片 || {};
function 存图(p) {
  if (!p || 图[p]) return;
  const v = 图源[p]; if (typeof v !== 'string') throw Error('包里没有图：' + p);
  const buf = Buffer.from(v.slice(v.indexOf(',') + 1), 'base64'), 名 = crypto.createHash('sha1').update(p).digest('hex').slice(0, 16) + '.png';
  fs.writeFileSync(path.join(输出, '图', 名), buf); 图[p] = '图/' + 名;
}
const 字段 = ['positions', 'uv', 'uv2', 'indices', 'depth', 'backUV', 'surface', 'shade', 'occlusionIndices'];
const 帧 = 选.map((x, i) => {
  const 块 = []; let 偏 = 0;
  const items = x.items.map(it => {
    const 数组 = {};
    for (const k of 字段) {
      const a = it[k]; if (a === undefined || a === null) continue;
      const 类 = a instanceof Float32Array ? 'f32' : a instanceof Uint16Array ? 'u16' : null;
      if (!类) throw Error('意外的数组类型：' + it.slot + '.' + k + ' ' + a?.constructor?.name);
      const b = Buffer.from(a.buffer, a.byteOffset, a.byteLength), pad = (4 - b.length % 4) % 4;
      数组[k] = [类, 偏, a.length]; 块.push(b, Buffer.alloc(pad)); 偏 += b.length + pad;
    }
    存图(it.image); 存图(it.image2); 存图(it.backImage);
    const o = { slot: it.slot, key: it.key, type: it.type, image: it.image, opacity: it.opacity, array: 数组 };
    if (it.image2) { o.image2 = it.image2; o.blend = it.blend }
    if (it.backImage) o.backImage = it.backImage;
    if (it.projected) { o.projected = true; o.depthRange = it.depthRange }
    if (it.dynamic) o.dynamic = true;
    return o;
  });
  const bin = '帧/' + String(i).padStart(3, '0') + '.bin';
  fs.writeFileSync(path.join(输出, bin), Buffer.concat(块));
  return { name: x.名, 段: x.段, t: x.t, view: x.view, bin, items, description: x.描述 };
});
fs.writeFileSync(path.join(输出, '帧.json'), JSON.stringify({ 版本: 1, 包: 包路径, 引擎: 引擎目录, image: 图, frame: 帧, innerSegments: 内部段 }, null, 1));
console.log(JSON.stringify({ 帧: 帧.length, 图: Object.keys(图).length, 项: 帧.reduce((s, f) => s + f.items.length, 0), 特征: 帧.map(f => f.name + '：' + [...特征(选[帧.indexOf(f)].items)].join('、')) }, null, 1));

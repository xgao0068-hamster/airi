'use strict';
const assert = require('node:assert/strict');
const source = require('./installed-pack.cjs').forAssetSpec();
const { engine, readPackage } = require(require('node:path').join(process.env.NATSUME_ASSETS_ROOT, '美术工作区/工具/引擎.cjs'));

const { pack } = readPackage(source);
const model = new engine.Model(pack);
const slots = new Map(pack.插槽.map(slot => [slot.名, slot]));
const pairs = [];
function pair(back, rim, hands) {
  const front = back + '.前袖';
  for (const key of [back, front, ...hands]) assert(slots.has(key), '缺少组件 ' + key);
  assert.deepEqual({ ...slots.get(front), 名: back }, slots.get(back), front + ' 应共用后袖的骨和挂点');
  const materials = pack.附件[back];
  assert.deepEqual(Object.keys(materials).sort(), Object.keys(pack.附件[front]).sort());
  for (const [key, { 图: backImage, ...mesh }] of Object.entries(materials)) {
    const { 图: frontImage, ...frontMesh } = pack.附件[front][key];
    assert.notEqual(backImage, frontImage, back + ' 不能拿整袖叠两层');
    assert.deepEqual(mesh, frontMesh, back + ' 的两片袖布应共用腕部网格');
  }
  pairs.push({ back, front, rim, hands });
}
for (const side of ['右', '左']) {
  const regular = ['常规三维.'+side+'手', '袖口.'+side+'手', '端点交接039.'+side+'手',
    '常规三维.'+side+'后腕', '常规三维.'+side+'前拇指'];
  const special = (prefix, pattern) => [...slots.keys()].filter(n =>
    n.startsWith(prefix+'.') && n.includes(side) && !n.includes('道具') && pattern.test(n));
  pair('正面.'+side+'袖后层', '正面.'+side+'袖口前沿', [...regular, '正面.'+side+'掌腕', '背手v2.'+side+'手.前']);
  pair('正面批量.'+side+'下袖', '正面批量.'+side+'袖口', [...regular,
    ...special('正面批量', /手$/).filter(n => !n.includes('后置')),
    side === '左' ? '正面批量.挥手张掌' : '正面批量.握壶拇指前景']);
  pair('互动批量.'+side+'下袖', '互动批量.'+side+'袖口前缘',
    [...regular, ...special('互动批量', /手|掌|食指/).filter(n => !n.includes('躲边'))]);
  pair('系统批量.'+side+'下袖', '系统批量.'+side+'袖口前沿',
    ['系统三维.'+side+'.手后', '系统三维.'+side+'.拇指前', ...special('系统批量', /手|掌|拇指/)]);
  pair('截图修订.'+side+'.下袖', '截图修订.'+side+'.前袖口', ['截图修订.'+side+'.三维手']);
  pair('背手深度.'+side+'.下袖.前', '背手深度.'+side+'.袖口.前', ['背手v2.'+side+'手.前']);
  pair('正面批量.'+side+'后置下袖', '正面批量.'+side+'后置袖口',
    ['背手v2.'+side+'手.后', '常规三维.'+side+'背手后', '正面批量.'+side+'后置手']);
}
pair('互动批量.躲边下袖', null, ['互动批量.躲边左支撑掌', '互动批量.躲边右支撑掌']);

const all = [...slots.keys()].sort();
const relevant = new Set(pairs.flatMap(p => [p.back, p.rim, ...p.hands]));
let samples = 0, overlaps = 0;
for (const [name, clip] of Object.entries(pack.动画)) {
  const events = new Set([0, clip.毫秒]);
  for (const [t, order] of clip.次序 ?? []) {
    assert.deepEqual([...order].sort(), all, name + ' 切换层序时应保留全部组件各一次');
    events.add(t);
  }
  for (const { back, front } of pairs)
    assert.deepEqual(clip.插槽[front], clip.插槽[back], name + ' 前后袖应同时切换和淡入淡出');
  for (const id of relevant) {
    const track = clip.插槽[id];
    for (const [t] of [...(track?.附件 ?? []), ...(track?.透明 ?? [])]) events.add(t);
  }
  const times = [...events].sort((a,b) => a-b);
  for (let i = 1; i < times.length; i++) events.add((times[i-1]+times[i])/2);
  for (const t of events) {
    const pose = model.sample(name, t);
    const visible = new Map();
    for (const [i, id] of pose.order.entries()) {
      const slot = pose.slots[id];
      if (slot.attachment != null && slot.opacity > .001) visible.set(id, i);
    }
    for (const { back, front, rim, hands } of pairs) {
      if (!visible.has(back)) continue;
      assert(visible.has(front), name+' '+t+'ms '+front+' 缺失');
      for (const hand of hands) {
        if (!visible.has(hand)) continue;
        const desc = name+' '+t+'ms '+hand;
        assert(visible.get(back) < visible.get(hand) && visible.get(hand) < visible.get(front), desc+' 应夹在两片袖之间');
        if (visible.has(rim)) assert(visible.get(rim) < visible.get(hand), desc+' 远侧包边应在手后');
        overlaps++;
      }
    }
    samples++;
  }
}
assert(overlaps > 0);
console.log(`  ${Object.keys(pack.动画).length} 段动作、${pairs.length} 组前后袖、${samples} 个采样时刻的层序通过`);

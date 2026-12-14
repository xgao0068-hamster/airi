// 在同一个提交上核对正式动作包与启用清单、正式礼的几何表现。
'use strict';
const fs = require('node:fs'), path = require('node:path');
const must = require('node:assert/strict').ok;
const 包 = require('./installed-pack.cjs').forAssetSpec();
const E = JSON.parse(fs.readFileSync(path.join(__dirname, 'enabled.json'), 'utf8'));
const S = JSON.parse(fs.readFileSync(包, 'utf8')).动作集;
must(S && S.动作 && S.姿势, '单入口包缺少动作集或姿势 ' + 包);
for (const n of E.actions) must(S.动作[n], '包里没有动作 ' + n);
for (const n of E.poses) must(S.姿势[n], '包里没有姿势 ' + n);
console.log('  ✓ 名单里的动作、姿势都能从当前桌面包进入');

const name = '示意';
const {readPackage, engine} = require(require('node:path').join(process.env.NATSUME_ASSETS_ROOT, '美术工作区/工具/引擎.cjs'));
const {pack, set} = readPackage(包);
const clip = set.动作[name].段;
const end = pack.动画[clip].毫秒;
const model = new engine.Model(pack);
function vertices(t, slot) {
  const d = model.drawables(model.sample(clip, t)).find(d => d.slot.endsWith(slot) && d.opacity > 0);
  must(d, t + 'ms 缺少可见的' + slot);
  return d.positions;
}
const headTop = t => Math.min(...vertices(t, '发箍').filter((_, i) => i % 2 === 1));
must(headTop(1100) - headTop(0) > 4 * pack.每点像素, '屈膝时头顶应明显下沉');
must(Math.abs(headTop(end) - headTop(0)) < 1, '结束应回到候命高度');
for (const shoe of ['左独立鞋', '右独立鞋']) {
  const rest = vertices(500, shoe);
  for (const t of [850, 1100, 1550, 1700]) {
    const step = vertices(t, shoe);
    must(step.length === rest.length && step.every((v, i) => Math.abs(v - rest[i]) < 1), shoe + '在行礼时滑动');
  }
}
console.log('  ✓ 示意时双鞋原地、头随屈膝下沉再回正');

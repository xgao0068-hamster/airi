// 在桌面待机的同一机位，核对换手、换衣片、收道具时相邻两帧的最终画面。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync, spawnSync } = require('node:child_process');
const binary = path.resolve(__dirname, '../../../engine/renderer/target/release/natsume-render');
if (process.env.ZHIMO_WHITEBOX) {   // 白盒模式（.github/ci/白盒.sh，PRO-446）：不起原生渲染器
  console.log('  跳过实机：白盒模式');
  process.exit(77);
}
const source = require('./installed-pack.cjs')();
if (!source || process.platform !== 'darwin' || !fs.existsSync(binary) ||
    spawnSync('/bin/launchctl', ['print', 'gui/'+process.getuid()], {stdio:'ignore'}).status !== 0) {
  console.log('  跳过：动作衔接验收需要桌面动作包和 macOS 绘制器');
  return;
}
const {readPackage, engine} = require(require('node:path').join(process.env.NATSUME_ASSETS_ROOT, '美术工作区/工具/引擎.cjs'));
const {pack} = readPackage(source);
const model = new engine.Model(pack);
const view = {width:206, height:248, dpr:1, zoom:1.3, density:pack.每点像素, rootX:103, rootY:193};
const face = {expression:'normal', blink:'open', visible:true};
const frames = [], pairs = [];
function check(name, t, nextName, u, allowed) {
  pairs.push({index:frames.length, label:name+' '+t+' → '+nextName+' '+u, allowed});
  for (const [clip, time] of [[name,t], [nextName,u]]) {
    frames.push({name:clip, view, bin:'empty.bin', items:[], description:{name:clip, t:time, face, view:{}}});
  }
}
const idle = '姿势.候命.停住';
for (const t of [380,450,1950,2000,2550]) check('动作.示意', t-1, '动作.示意', t, 64);
for (const clip of ['动作.倒茶', '姿势.坐窗口边沿.退出', '动作.音量提高.中', '动作.屏幕突然变亮']) {
  const end = pack.动画[clip].毫秒;
  check(clip, end-1, clip, end, 4);
  check(clip, end, idle, 0, 32);
}
check('姿势.坐窗口边沿.退出', 839, '姿势.坐窗口边沿.退出', 840, 64);
for (const clip of ['动作.复制成功', '动作.粘贴成功', '动作.粘贴成功.宿主接管']) {
  const slot = '系统批量.道具.卡片';
  const t = pack.动画[clip].插槽[slot].附件[0][0];
  check(clip, t-1, clip, t, 24);
  const opacity = u => model.sample(clip,u).slots[slot].opacity;
  assert(opacity(t) === 0 && opacity(t+60) > .1 && opacity(t+60) < .9 && opacity(t+120) === 1, clip+' 卡片须在手边渐次显现');
}
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'natsume-motion-'));
try {
  fs.writeFileSync(path.join(dir,'empty.bin'),'');
  fs.writeFileSync(path.join(dir,'帧.json'), JSON.stringify({image:{}, frame:frames}));
  execFileSync(binary, ['核心对照',dir,path.resolve(source),dir], {stdio:'pipe'});
  const pixels = i => fs.readFileSync(path.join(dir, String(i).padStart(3,'0')+'.rgba'));
  for (const {index, label, allowed} of pairs) {
    const a = pixels(index), b = pixels(index+1);
    let changed = 0;
    for (let i=0; i<a.length; i+=4) {
      if ([0,1,2,3].some(c => Math.abs(a[i+c]-b[i+c]) > 16)) changed++;
    }
    assert(changed <= allowed, label+' 有 '+changed+' 个像素跳变，容许 '+allowed);
  }
  console.log('  示意、倒茶、扶沿、系统反馈及卡片的 '+pairs.length+' 处画面衔接通过');
} finally {
  fs.rmSync(dir, {recursive:true, force:true});
}

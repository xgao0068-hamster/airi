// 桌面动作包里 #168（托腮换简化手）和 #170（网络未接通退出收线头）的回归：只读当前桌面包（natsume.lua 的 modulePack，
// 或 NATSUME_PACK 指的文件），不出图。0.3.13 上 6 条里 4 条失败（托腮旧手、线头末帧、线头突然消失、托腮打断被拒），0.3.15 起全过。
// #182 第二批加的两条（网络九段、全包附件不再指向旧五指图集）在 0.3.15 上失败，0.3.16 起全过。
// 白盒模式跳过。跑：sh test/run.sh chin-rest-wire
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync } = require('node:child_process');

if (process.env.ZHIMO_WHITEBOX === '1') {
  console.log('  跳过素材：需要已安装的骨骼包和美术工具');
  process.exit(77);
}
const source = require('./installed-pack.cjs')();
const { engine, readPackage, engineDirectory } = require('../../../engine/core/wasm/art-test-engine.cjs');
const { pack, set } = readPackage(source);
const model = new engine.Model(pack);
const OLD = '三维手/五指-原UV-旧图皮肤图集.png';
const WIRES = ['系统批量.道具.网络线头左', '系统批量.道具.网络线头右'];
const step = 1000 / 60;

let pass = 0, fail = 0;
const it = (name, fn) => { try { fn(); pass++; console.log('  ✓ ' + name); } catch (e) { fail++; console.log('  ✗ ' + name + '\n      ' + e.message); } };
const times = clip => { const end = pack.动画[clip].毫秒, out = []; for (let t = 0; t < end; t += step) out.push(t); out.push(end); return out; };
const visible = (pose, id) => { const s = pose.slots[id]; return s && s.attachment != null && s.opacity > 0.001 ? s.opacity : 0; };
const poseClips = name => ['进入', '停住', '退出'].map(k => { const c = set.姿势[name]?.[k]; assert(c && pack.动画[c], '姿势 ' + name + ' 缺' + k); return c; });

it('#168 托腮四段（独立动作 + 姿势进入/停住/退出）逐帧都不再画旧五指图集', () => {
  const clips = [set.动作.托腮?.段 ?? '动作.托腮', ...poseClips('托腮')];
  const bad = [];
  for (const clip of clips) {
    assert(pack.动画[clip], '包里没有 ' + clip);
    for (const t of times(clip)) {
      const pose = model.sample(clip, t);
      for (const id of pose.order) {
        if (!visible(pose, id)) continue;
        const a = pack.附件[id]?.[pose.slots[id].attachment];
        if (a && (a.图 === OLD || a.背图 === OLD)) bad.push(`${clip} ${Math.round(t)}ms ${id}/${pose.slots[id].attachment}`);
      }
    }
  }
  assert(bad.length === 0, '还在用旧五指手：' + [...new Set(bad.map(x => x.replace(/ \d+ms/, '')))].join('、'));
});

const oldOn = (clip, t, pose) => {
  const bad = [];
  for (const id of pose.order) {
    if (!visible(pose, id)) continue;
    const a = pack.附件[id]?.[pose.slots[id].attachment];
    if (a && (a.图 === OLD || a.背图 === OLD)) bad.push(`${clip} ${id}/${pose.slots[id].attachment}`);
  }
  return bad;
};

it('#182 网络九段（断开、恢复、未接通的接线手）逐帧都不再画旧五指图集', () => {
  // 段名照验收 #182 issuecomment-7248977340 列的九段（网络断开的三段姿势不在动作集的姿势表里，直接按段名查）
  const clips = ['动作.网络断开', '动作.网络恢复', '姿势.网络断开.进入', '姿势.网络断开.停住', '姿势.网络断开.退出',
    '姿势.网络未接通.进入', '姿势.网络未接通.停住', '姿势.网络未接通.退出', '姿势.网络恢复.退出'];
  const bad = [];
  for (const clip of clips) {
    assert(pack.动画[clip], '包里没有 ' + clip);
    for (const t of times(clip)) bad.push(...oldOn(clip, t, model.sample(clip, t)));
  }
  assert(bad.length === 0, '还在用旧五指手：' + [...new Set(bad)].join('、'));
});

it('#182 / #168 第 3 条：全包附件（含闲置的）一个都不再指向旧五指图集', () => {
  const left = [];
  for (const [slot, list] of Object.entries(pack.附件 || {})) {
    for (const [name, a] of Object.entries(list || {})) if (a && (a.图 === OLD || a.背图 === OLD)) left.push(slot + '/' + name);
  }
  assert(left.length === 0, '旧图集引用还剩 ' + left.length + '：' + left.slice(0, 8).join('、'));
});

it('#170 网络未接通：停住时两侧线头看得见（线圈保留）', () => {
  const [, hold] = poseClips('网络未接通');
  const pose = model.sample(hold, 0);
  for (const id of WIRES) assert(visible(pose, id) > 0.5, hold + ' 首帧 ' + id + ' 应可见');
});

it('#170 网络未接通退出：末帧两侧线头已收掉，和候命一致', () => {
  const [, , exit] = poseClips('网络未接通');
  const end = model.sample(exit, pack.动画[exit].毫秒), idle = model.sample(set.姿势.候命.停住, 0);
  for (const id of WIRES) {
    assert(visible(idle, id) === 0, '候命里 ' + id + ' 应不可见');
    assert(visible(end, id) === 0, exit + ' 末帧 ' + id + ' 仍可见（换到候命会突然消失）');
  }
});

it('#170 网络未接通退出：线头逐帧淡出，不在某一帧突然消失（含接候命那一帧）', () => {
  const [, , exit] = poseClips('网络未接通');
  const frames = times(exit).map(t => model.sample(exit, t)).concat([model.sample(set.姿势.候命.停住, 0)]);
  for (const id of WIRES) {
    let worst = 0, at = 0;
    for (let i = 1; i < frames.length; i++) {
      const drop = visible(frames[i - 1], id) - visible(frames[i], id);
      if (drop > worst) { worst = drop; at = i; }
    }
    assert(worst <= 0.25, `${id} 在第 ${at} 帧一下子少了 ${worst.toFixed(2)} 的不透明度`);
  }
});

it('对照：普通断线/恢复反馈（netDown/netUp，及从网络未接通接的恢复退出）末帧线头照旧收掉', () => {
  const clips = ['网络断开', '网络恢复'].map(n => set.动作[n]?.段 ?? '动作.' + n); // rename:keep-legacy 动作集里的动作名是骨骼包数据，不是渲染器契约键
  const fromPose = set.动作.网络恢复?.从姿势?.网络未接通;
  if (fromPose) clips.push(fromPose);
  for (const clip of clips) {
    const end = model.sample(clip, pack.动画[clip].毫秒);
    for (const id of WIRES) assert(visible(end, id) === 0, clip + ' 末帧 ' + id + ' 仍可见');
  }
});

it('#168 独立托腮中途打断（1/3、2/3）接受取消、回到候命', () => {
  const out = fs.mkdtempSync(path.join(os.tmpdir(), 'natsume-chin-'));
  try {
    const assets = process.env.NATSUME_ASSETS_ROOT;
    const check = process.env.NATSUME_ART_CHECK ||
      (assets && path.resolve(assets, '../hammerspoon/plugins/natsume/美术检验.cjs'));
    assert.ok(check, '请用 NATSUME_ART_CHECK 指定美术检验脚本');
    execFileSync(process.execPath, [check, out, source, '托腮'], {
      env: { ...process.env, ENGINE: engineDirectory },
      stdio: 'pipe',
    });
    const report = JSON.parse(fs.readFileSync(path.join(out, '检验.json'), 'utf8'));
    const action = report.项.find(x => x.名 === '托腮' && x.种 === '动作');
    assert(action, '美术检验没有跑到托腮动作');
    assert(action.打断.length === 2, '应在 1/3、2/3 各打断一次');
    for (const s of action.打断) {
      assert(s.取消?.接受 === true, `${s.比例} 处打断被拒：${s.取消?.原因}`);
      assert(s.段序.at(-1) === '姿势.候命.停住', '打断后没回到候命');
    }
  } finally {
    fs.rmSync(out, { recursive: true, force: true });
  }
});

console.log(`\n${pass} 过，${fail} 失败`);
process.exitCode = fail ? 1 : 0;

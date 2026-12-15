// PRO-435：接入美术 0.3.19 的原地待机动作「换重心」（PRO-434 交稿，PRO-380 拆出的第一个待机动作）。
// 配置：natsume.lua 的桌面包指到 当前版本；当前版本的运行时宿主由清单组装；enabled.json 的「动作」「日常」有换重心、「窗口上」没有，
//   它不在 FOCUS_ONLY 里（和专注里的「专注换重心」是两个动作）；清单和分件均入库，整包 SHA-256 和交付登记一致，
//   增量交稿的补丁文件已经删掉。
// 真包：动作集有换重心、段在包里、从候命播（没有从姿势）、时长 2.5–4 秒；取消接续是原轨反向（拖起、叫她能接上）。
// 在 a37d40c5（dev，包还是 0.3.18）上：配置 5 条全失败。未组装时真包那几条跳过（CI 就是这样；Mac 黑盒里要求不出现「跳过」）。
// 跑：sh hammerspoon/test/run.sh weight-shift_spec.js
'use strict';
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');

const { execFileSync } = require('node:child_process');
const dir = __dirname;
const app = path.resolve(dir, '../../..');            // integrations/natsume-hammerspoon/
const read = p => fs.readFileSync(p, 'utf8');
const lua = read(path.join(dir, 'natsume.lua'));
const E = JSON.parse(read(path.join(dir, 'enabled.json')));
const NAME = '换重心', CLIP = '动作.换重心', VER = '0.3.25';
const assets = process.env.NATSUME_ASSETS_ROOT;
const verDir = assets && path.join(assets, '美术工作区/outputs/桌面骨骼包', VER);
const registeredSHA = assets && JSON.parse(read(path.join(verDir, '交付登记.json'))).SHA256['宿主入口.local.json'];
const sha256 = bytes => crypto.createHash('sha256').update(bytes).digest('hex');

const root = assets && path.resolve(assets, '../..');
const host = assets && path.join(verDir, '宿主入口.local.json');
const git = (...args) => execFileSync('git', args, { cwd: root, encoding: 'utf8' });

let pass = 0, fail = 0;
const it = (name, fn) => { try { fn(); pass++; console.log('  ✓ ' + name); } catch (e) { fail++; console.log('  ✗ ' + name + '\n      ' + e.message); } };

const assetCase = (name, fn) => assets ? it(name, fn) : console.log('  跳过外部素材：' + name);

console.log('配置');
it(`natsume.lua 的桌面包指到 ${VER}`, () => {
  assert.equal(lua.match(/^\s*modulePack\s*=\s*"([^"]+)"/m)?.[1], `美术工作区/outputs/桌面骨骼包/${VER}/宿主入口.local.json`);
});
assetCase(`.gitignore 忽略 ${VER} 的组装产物，整包不在索引里`, () => {
  git('check-ignore', '-q', '--', host);
  assert.equal(git('ls-files', '--', host), '');
});
it('enabled.json：「动作」「日常」有换重心，「窗口上」没有', () => {
  assert(E.actions.includes(NAME), '动作里没有换重心');
  assert(E.daily.includes(NAME), '日常里没有换重心（闲时挑不到）');
  assert(!E.onWindow.includes(NAME), '换重心不该进窗口上');
});
it('换重心不在 FOCUS_ONLY 里（专注里的是「专注换重心」，另一个动作）', () => {
  const line = lua.match(/^local FOCUS_ONLY = \{([^\n]*)\}/m)?.[1] ?? '';
  assert(line.includes('["专注换重心"] = true'), 'FOCUS_ONLY 应该还有专注换重心');
  assert(!line.includes(`["${NAME}"]`), 'FOCUS_ONLY 里有换重心：日常挑不到');
});
assetCase(`${VER} 清单和分件都已入库，SHA 对上登记；补丁文件已删`, () => {
  assert.match(registeredSHA, /^[0-9a-f]{64}$/);
  const manifestFile = path.join(verDir, '组装清单.json');
  const manifest = JSON.parse(read(manifestFile));
  assert.equal(manifest.SHA256, registeredSHA);
  assert.equal(manifest.格式, 1);
  const parts = path.resolve(verDir, '../分件');
  const tracked = new Set(git('ls-files', '-z', '--', manifestFile, parts).split('\0'));
  assert(tracked.has(path.relative(root, manifestFile)));
  const kinds = new Set();
  for (const [kind, value] of manifest.顺序) {
    kinds.add(kind);
    if (kind === '字面') continue;
    assert.match(value, /^[0-9a-f]{64}$/);
    assert(['片段', '图片'].includes(kind));
    const file = path.join(parts, kind, value + (kind === '图片' ? '.png' : '.json'));
    assert(tracked.has(path.relative(root, file)), file + ' 未入库');
    const bytes = fs.readFileSync(file);
    const pointer = kind === '图片' && bytes.length < 200 &&
      bytes.toString().match(/^version https:\/\/git-lfs.github.com\/spec\/v1\noid sha256:([0-9a-f]{64})\nsize \d+\n$/);
    assert.equal(pointer ? pointer[1] : sha256(bytes), value, file);
  }
  assert.deepEqual(kinds, new Set(['字面', '片段', '图片']));
  if (fs.existsSync(host)) assert.equal(sha256(fs.readFileSync(host)), registeredSHA);
  assert.deepEqual(fs.readdirSync(verDir).filter(f => f.endsWith('.bsdiff')), [], '补丁文件还在');
});

// 指针检出也能核对实际入库的动作集和动画目录。图片内容不参与选段。
const loadHost = dir => {
  const manifest = JSON.parse(read(path.join(dir, '组装清单.json')));
  return JSON.parse(manifest.顺序.map(([kind, value]) => {
    if (kind === '片段') return read(path.join(dir, '../分件/片段', value + '.json'));
    return kind === '字面' ? value : '';
  }).join(''));
};
const verDir20 = assets && path.join(path.dirname(verDir), '0.3.20');
const verDir21 = assets && path.join(path.dirname(verDir), '0.3.21');
const verDir22 = assets && path.join(path.dirname(verDir), '0.3.22');
const verDir23 = assets && path.join(path.dirname(verDir), '0.3.23');
const verDir24 = assets && path.join(path.dirname(verDir), '0.3.24');
const verDir25 = assets && path.join(path.dirname(verDir), '0.3.25');
assetCase('0.3.20 分件中的十二段均登记到对应坐姿，启用名单只把三个轻动作列入坐沿闲时', () => {
  const host = loadHost(verDir20);
  const set = host.动作集, clips = host.骨骼包.动画;
  assert.equal(host.版本, '0.3.20');
  assert.equal(host.骨骼包.版本, '0.3.20');
  assert.equal(set.版本, '0.3.20');
  assert.equal(JSON.parse(read(path.join(verDir20, '交付登记.json'))).SHA256['宿主入口.local.json'], '7e9f85abdc1177ebd702bfbeaf5ad3f3108d77904152aafb577a5a3f0eea8d66');
  const names = ['坐沿换手', '坐沿晃脚', '坐沿往下看'];
  assert.deepEqual(E.sitEdgeIdle, names);
  for (const n of [...names, '坐沿碰手']) {
    assert(E.actions.includes(n) && !E.daily.includes(n) && !E.onWindow.includes(n));
  }
  const expected = new Set(names.map(n => set.动作[n].从姿势.坐窗口边沿));
  expected.add(set.姿势.坐窗口边沿.拎起);
  assert(E.interactions.includes('碰手'));
  for (const side of ['左', '右']) {
    const pose = '坐沿伸手' + side;
    assert(E.poses.includes(pose));
    assert(set.锚点[side + '碰手掌心']);
    for (const phase of ['进入', '停住', '退出']) expected.add(set.姿势[pose][phase]);
    expected.add(set.动作.坐沿碰手.从姿势[pose]);
  }
  const registry = JSON.parse(read(path.join(verDir20, '交付登记.json')));
  assert.equal(expected.size, 12);
  assert.deepEqual(expected, new Set(registry.新增段));
  for (const n of expected) assert.equal(clips[n].毫秒, registry.段表[n].时长, n);
});


// PRO-564：0.3.21 在 0.3.20 上只加语音侧耳听和等字七段（美术 PRO-411），整包 SHA 对上登记；段时长和取消接续照登记。
assetCase('0.3.21 分件新增的七段、姿势和取消接续都登记齐，时长对上交付登记', () => {
  const host = loadHost(verDir21);
  const set = host.动作集, clips = host.骨骼包.动画;
  assert.equal(host.版本, '0.3.21');
  assert.equal(host.骨骼包.版本, '0.3.21');
  assert.equal(set.版本, '0.3.21');
  assert.equal(JSON.parse(read(path.join(verDir21, '交付登记.json'))).SHA256['宿主入口.local.json'], '96e4587abe4b75cf296872a5eb94322b2ff0a2a164d4f1a0233e2701047586c9');
  const registry = JSON.parse(read(path.join(verDir21, '交付登记.json')));
  assert.equal(registry.继承版本, '0.3.20');
  const names = ['姿势.侧耳听.进入', '姿势.侧耳听.停住', '姿势.侧耳听.退出',
    '姿势.等字.进入', '姿势.等字.停住', '姿势.等字.退出', '姿势.侧耳听.转等字'];
  assert.deepEqual(Object.keys(registry.段表).sort(), [...names].sort());
  for (const n of names) {
    assert(clips[n], n + ' 不在动画目录');
    assert.equal(clips[n].毫秒, registry.段表[n].时长, n);
    assert(set.取消接续[n], n + ' 没登记取消接续');
  }
  for (const pose of ['侧耳听', '等字']) {
    assert.deepEqual(set.姿势[pose], { 进入: `姿势.${pose}.进入`, 停住: `姿势.${pose}.停住`, 退出: `姿势.${pose}.退出`, 状态: '候选' });
  }
  assert.equal(set.取消接续['姿势.侧耳听.转等字'].段, '姿势.等字.退出');
  assert.equal(set.取消接续['姿势.侧耳听.停住'].段, '姿势.侧耳听.退出');
  assert.equal(set.取消接续['姿势.等字.停住'].段, '姿势.等字.退出');
  assert.equal(set.取消接续['姿势.侧耳听.进入'].方式, '原轨反向');
});

// PRO-565：0.3.22 在 0.3.21 上只加拿纸姿势四段和三个动作的「从拿纸」变体（美术 PRO-412）；整包 SHA 对上登记，段时长和取消接续照登记。
assetCase('0.3.22 分件新增的七段、拿纸姿势和取消接续都登记齐，时长对上交付登记', () => {
  const host = loadHost(verDir22);
  const set = host.动作集, clips = host.骨骼包.动画;
  assert.equal(host.版本, '0.3.22');
  assert.equal(host.骨骼包.版本, '0.3.22');
  assert.equal(set.版本, '0.3.22');
  const registry = JSON.parse(read(path.join(verDir22, '交付登记.json')));
  assert.equal(registry.SHA256['宿主入口.local.json'], '5b335a87433f6b12051912ca0b3d7fdc34d916215f9028ff301a962f9ee05e51');
  assert.equal(registry.继承版本, '0.3.21');
  assert.equal(registry.底稿SHA256, '96e4587abe4b75cf296872a5eb94322b2ff0a2a164d4f1a0233e2701047586c9');
  assert.equal(registry.补丁SHA256, '9c7415deb5ac0d9bb007a0363218e0a78270c3891efaa7f53806f39a38e06d57');
  const names = ['姿势.拿纸.进入', '姿势.拿纸.停住', '姿势.拿纸.退出', '姿势.拿纸.取消退出',
    '动作.复制成功.从拿纸', '动作.粘贴成功.从拿纸', '动作.保存完成.从拿纸'];
  assert.deepEqual(Object.keys(registry.段表).sort(), [...names].sort());
  for (const n of names) {
    assert(clips[n], n + ' 不在动画目录');
    assert.equal(clips[n].毫秒, registry.段表[n].时长, n);
    assert(set.取消接续[n], n + ' 没登记取消接续');
  }
  assert.deepEqual(set.姿势.拿纸, { 进入: '姿势.拿纸.进入', 停住: '姿势.拿纸.停住', 退出: '姿势.拿纸.退出', 状态: '候选' });
  for (const a of ['复制成功', '粘贴成功', '保存完成']) { // rename:keep-legacy 动作集里的动作名是骨骼包数据，不是渲染器契约键
    assert.equal(set.动作[a].从姿势.拿纸, `动作.${a}.从拿纸`, a);
    assert.equal(set.动作[a].段, `动作.${a}`, a + ' 原来的段不能丢');
  }
  // 复制、粘贴的拿纸变体接回拿纸停住，保存变体回候命（登记的接法）
  assert.equal(registry.段表['动作.复制成功.从拿纸'].止, '姿势.拿纸.停住');
  assert.equal(registry.段表['动作.粘贴成功.从拿纸'].止, '姿势.拿纸.停住');
  assert.equal(registry.段表['动作.保存完成.从拿纸'].止, '姿势.候命.停住');
  assert.equal(set.取消接续['姿势.拿纸.停住'].段, '姿势.拿纸.取消退出');
  assert.equal(set.取消接续['姿势.拿纸.进入'].方式, '原轨反向');
});

// PRO-635：0.3.23 在 0.3.22 上只加递茶姿势和碰杯（美术 PRO-625，用户 12-09 确认上衣撕裂已修好）；整包 SHA 对上登记；段时长和取消接续照登记。
assetCase('0.3.23 分件新增的五段、递茶姿势、碰杯和取消接续都登记齐，时长对上交付登记', () => {
  const host = loadHost(verDir23);
  const set = host.动作集, clips = host.骨骼包.动画;
  assert.equal(host.版本, '0.3.23');
  assert.equal(host.骨骼包.版本, '0.3.23');
  assert.equal(set.版本, '0.3.23');
  const registry = JSON.parse(read(path.join(verDir23, '交付登记.json')));
  assert.equal(registry.SHA256['宿主入口.local.json'], '9143ae6517441d489145582240fddd17b05fb1781c347c7482e66705b8dd6b1a');
  assert.equal(registry.继承版本, '0.3.22');
  assert.equal(registry.底稿SHA256, '5b335a87433f6b12051912ca0b3d7fdc34d916215f9028ff301a962f9ee05e51');
  const names = ['姿势.递茶.进入', '姿势.递茶.停住', '姿势.递茶.退出', '姿势.递茶.取消退出', '动作.碰杯'];
  assert.deepEqual(Object.keys(registry.段表).sort(), [...names].sort());
  const ms = { '姿势.递茶.进入': 820, '姿势.递茶.停住': 2600, '姿势.递茶.退出': 820, '姿势.递茶.取消退出': 300, '动作.碰杯': 1220 };
  for (const n of names) {
    assert(clips[n], n + ' 不在动画目录');
    assert.equal(clips[n].毫秒, registry.段表[n].时长, n);
    assert.equal(clips[n].毫秒, ms[n], n);
    assert(set.取消接续[n], n + ' 没登记取消接续');
  }
  assert.deepEqual(set.姿势.递茶, { 进入: '姿势.递茶.进入', 停住: '姿势.递茶.停住', 退出: '姿势.递茶.退出', 状态: '候选' });
  assert.deepEqual(set.动作.碰杯, { 段: '动作.碰杯', 从姿势: { 递茶: '动作.碰杯' }, 状态: '候选' });
  // 碰杯从递茶停住起、自己回候命（不是姿势内动作）；正式退出和取消退出也回候命
  assert.equal(registry.段表['动作.碰杯'].起, '姿势.递茶.停住');
  assert.equal(registry.段表['动作.碰杯'].止, '姿势.候命.停住');
  assert.equal(registry.段表['姿势.递茶.退出'].止, '姿势.候命.停住');
  assert.equal(registry.段表['姿势.递茶.取消退出'].止, '姿势.候命.停住');
  assert.equal(set.取消接续['姿势.递茶.停住'].段, '姿势.递茶.取消退出');
  assert.equal(set.取消接续['姿势.递茶.进入'].方式, '原轨反向');
  // 0.3.22 的拿纸姿势和持续姿势（PRO-565）要保留
  assert(set.姿势.拿纸 && clips['姿势.拿纸.停住'], '0.3.22 的拿纸不能丢');
});
it('enabled.json 启用了递茶（姿势）和碰杯（动作）；碰杯只从递茶里发，不进轮盘、口令、日常（TEA.only）', () => {
  assert(E.poses.includes('递茶'), 'enabled.json 的「姿势」要有递茶');
  assert(E.actions.includes('碰杯'), 'enabled.json 的「动作」要有碰杯');
  for (const k of ['daily', 'onWindow', 'sitEdgeIdle']) assert(!E[k].includes('碰杯'), '碰杯不该进 ' + k);
  const line = lua.match(/^local TEA = \{ only = \{([^}]*)\}/m)?.[1] ?? '';
  assert(line.includes('["碰杯"] = true'), 'TEA.only 里要有碰杯');
});

// PRO-636：0.3.24 在 0.3.23 上只加两段原地待机动作（美术 PRO-380）；整包 SHA 对上登记；段时长和取消接续照登记。
const IDLE_NEW = { '抚平围裙': 3040, '背手侧看': 3500 };
assetCase('0.3.24 分件新增抚平围裙、背手侧看两段，从候命起、回候命，取消原轨反向', () => {
  const host = loadHost(verDir24);
  const set = host.动作集, clips = host.骨骼包.动画;
  assert.equal(host.版本, '0.3.24');
  assert.equal(host.骨骼包.版本, '0.3.24');
  assert.equal(set.版本, '0.3.24');
  const registry = JSON.parse(read(path.join(verDir24, '交付登记.json')));
  assert.equal(registry.SHA256['宿主入口.local.json'], '66dfb57683c0e53c9af211f23e13758033fc9bc9159cada1dcb391494e939cc5');
  assert.equal(registry.继承版本, '0.3.23');
  assert.equal(registry.底稿SHA256, '9143ae6517441d489145582240fddd17b05fb1781c347c7482e66705b8dd6b1a');
  assert.deepEqual(Object.keys(registry.段表).sort(), Object.keys(IDLE_NEW).map(n => '动作.' + n).sort());
  for (const [n, ms] of Object.entries(IDLE_NEW)) {
    const clip = '动作.' + n;
    assert(clips[clip], clip + ' 不在动画目录');
    assert.equal(clips[clip].毫秒, ms, n);
    assert.equal(registry.段表[clip].时长, ms, n);
    assert.notEqual(clips[clip].循环, true, n);
    assert.equal(registry.段表[clip].起, '姿势.候命.停住', n);
    assert.equal(registry.段表[clip].止, '姿势.候命.停住', n);
    assert.equal(set.动作[n]?.段, clip, n);
    assert.equal(set.动作[n].从姿势, undefined, n + ' 不该只从某个姿势播');
    assert.equal(set.取消接续[clip]?.方式, '原轨反向', n);
  }
  // 以前的换重心、拿纸、递茶、碰杯要保留
  assert(set.动作[NAME] && clips[CLIP], '换重心不能丢');
  assert(set.姿势.拿纸 && clips['姿势.拿纸.停住'], '0.3.22 的拿纸不能丢');
  assert(set.姿势.递茶 && set.动作.碰杯 && clips['动作.碰杯'], '0.3.23 的递茶、碰杯不能丢');
});
it('enabled.json：抚平围裙、背手侧看进「动作」「日常」，不进「窗口上」「坐沿闲时」，也不是专注或递茶专用', () => {
  const only = [lua.match(/^local FOCUS_ONLY = \{([^\n]*)\}/m)?.[1], lua.match(/^local TEA = \{ only = \{([^}]*)\}/m)?.[1]];
  assert(only.every(Boolean), '找不到 FOCUS_ONLY 或 TEA.only');
  for (const n of Object.keys(IDLE_NEW)) {
    assert(E.actions.includes(n), '动作里没有' + n);
    assert(E.daily.includes(n), '日常里没有' + n + '（闲时挑不到）');
    for (const k of ['onWindow', 'sitEdgeIdle']) assert(!E[k].includes(n), n + ' 不该进' + k);
    for (const line of only) assert(!line.includes(`["${n}"]`), n + ' 被标成了专用动作');
  }
});

// PRO-696：0.3.25 在 0.3.24 上只加三段（美术 PRO-669）；整包 SHA 对上登记；段时长和取消接续照登记。
const SCENE_NEW = { '张望': [2400, '原轨反向'], '整理杯子': [2800, '播完原段'], '脚尖轻点': [1560, '原轨反向'] };
assetCase('0.3.25 分件新增张望、整理杯子、脚尖轻点三段，从候命起、回候命，取消接续照登记', () => {
  const host = loadHost(verDir25);
  const set = host.动作集, clips = host.骨骼包.动画;
  assert.equal(host.版本, '0.3.25');
  assert.equal(host.骨骼包.版本, '0.3.25');
  assert.equal(set.版本, '0.3.25');
  const registry = JSON.parse(read(path.join(verDir25, '交付登记.json')));
  assert.equal(registry.SHA256['宿主入口.local.json'], 'e33aa6477e08c1f32e17f771577679083cbf68dc58a866ec4658c95301b47e67');
  assert.equal(registry.继承版本, '0.3.24');
  assert.equal(registry.底稿SHA256, '66dfb57683c0e53c9af211f23e13758033fc9bc9159cada1dcb391494e939cc5');
  assert.deepEqual(Object.keys(registry.段表).sort(), Object.keys(SCENE_NEW).map(n => '动作.' + n).sort());
  const before = loadHost(verDir24).骨骼包.动画;
  assert.deepEqual(Object.keys(clips).filter(c => !before[c]).sort(), Object.keys(registry.段表).sort());
  assert.deepEqual(Object.keys(before).filter(c => !clips[c]), [], '0.3.24 的段不能丢');
  for (const [n, [ms, cancel]] of Object.entries(SCENE_NEW)) {
    const clip = '动作.' + n;
    assert(clips[clip], clip + ' 不在动画目录');
    assert.equal(clips[clip].毫秒, ms, n);
    assert.equal(registry.段表[clip].时长, ms, n);
    assert.notEqual(clips[clip].循环, true, n);
    assert.equal(registry.段表[clip].起, '姿势.候命.停住', n);
    assert.equal(registry.段表[clip].止, '姿势.候命.停住', n);
    assert.equal(set.动作[n]?.段, clip, n);
    assert.equal(set.动作[n].从姿势, undefined, n + ' 不该只从某个姿势播');
    assert.equal(set.取消接续[clip]?.方式, cancel, n);
  }
});
it('enabled.json：张望、整理杯子、脚尖轻点只进「动作」，不进「日常」「窗口上」「坐沿闲时」，也不是专注或递茶专用', () => {
  const only = [lua.match(/^local FOCUS_ONLY = \{([^\n]*)\}/m)?.[1], lua.match(/^local TEA = \{ only = \{([^}]*)\}/m)?.[1]];
  assert(only.every(Boolean), '找不到 FOCUS_ONLY 或 TEA.only');
  for (const n of Object.keys(SCENE_NEW)) {
    assert(E.actions.includes(n), '动作里没有' + n);
    for (const k of ['daily', 'onWindow', 'sitEdgeIdle']) assert(!E[k].includes(n), n + ' 不该进' + k);
    for (const line of only) assert(!line.includes(`["${n}"]`), n + ' 被标成了专用动作');
  }
});

console.log(`\n${pass} 过，${fail} 失败`);
process.exit(fail ? 1 : 0);

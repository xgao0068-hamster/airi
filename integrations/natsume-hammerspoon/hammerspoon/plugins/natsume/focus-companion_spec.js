// #236 切包 0.3.17（#171 第 4 组专注陪伴）：宿主配置和桌面包对得上。不出图、不跑引擎。
// 前半（配置）总跑：natsume.lua 的包指到 0.3.17、shell.json study 的回话姿势是专注陪伴、enabled.json 启用了专注陪伴和三个动作、
//   这三个动作在 natsume.lua 的 FOCUS_ONLY 里（不进 M.gestures()，日常和快捷轮盘挑不到）、.gitignore 放行 0.3.17 的宿主入口。
// 后半（真包）读当前桌面包（natsume.lua 的 modulePack，或 NATSUME_PACK）：shell.json「姿势内动作」每个动作都给姿势登记了「从姿势」段、
//   段在包里；专注完成也有从专注陪伴的段；专注停住、翻页段、换重心段的取消接续都指到包里的 姿势.专注陪伴.取消退出；包和交付登记的 SHA-256 一致。
// 把 natsume.lua、shell.json、enabled.json、.gitignore 换回 d91cfd5d（PR #254，包还是 0.3.16）：配置 5 条里 4 条失败（姿势内动作表 #254 已有，照过），
// 真包 4 条里 3 条失败（0.3.16 没有专注陪伴；SHA 那条照过）。
// #280 切包 0.3.18（返场）：包指到 0.3.18、.gitignore 放行 0.3.18、shell.json「返场段」声明专注陪伴 → 姿势.专注陪伴.返场；
//   真包里有这一段（动作集姿势表照旧只登记进入 / 停住 / 退出，返场由外壳声明）、返场段的取消接续是原轨反向。
//   在旧头 228f3006（#279，0.3.17）上：配置 3 条失败（包路径、.gitignore、返场段），真包 2 条失败（0.3.17 没有返场段；SHA 那条照过）。
// 包还是 Git LFS 指针时真包那几条跳过（打印「跳过」；Mac 清单里要求不出现「跳过」）。跑：sh test/run.sh 专注陪伴
'use strict';
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync } = require('node:child_process');

const dir = __dirname;
const app = path.resolve(dir, '../../..');                 // Hammerspoon-界面设计/
const read = p => fs.readFileSync(p, 'utf8');
const lua = read(path.join(dir, 'natsume.lua'));
const shell = JSON.parse(read(path.join(app, 'engine/core/shell.json')));
const E = JSON.parse(read(path.join(dir, 'enabled.json')));
const POSE = '专注陪伴';
const ACTIONS = ['专注翻页', '专注换重心', '专注完成'];
const RETURN = '姿势.专注陪伴.返场';
const VER = '0.3.25';

let pass = 0, fail = 0;
const it = (name, fn) => { try { fn(); pass++; console.log('  ✓ ' + name); } catch (e) { fail++; console.log('  ✗ ' + name + '\n      ' + e.message); } };

// 在宿主入口所在的工作树里查忽略规则：素材可以在本仓库里，也可以在另一个仓库或普通目录里。
// 返回 false 表示它不在任何 git 工作树里，没有可查的忽略规则。
function checkHostIgnored(host) {
  const git = (...args) => execFileSync('git', args,
    { cwd: path.dirname(host), stdio: 'pipe', env: { ...process.env, LC_ALL: 'C' } });
  try { git('rev-parse', '--show-toplevel'); } catch (e) {
    if (String(e.stderr).includes('not a git repository')) return false;
    throw e;
  }
  git('check-ignore', '-q', '--', path.basename(host));
  return true;
}

console.log('宿主入口的忽略规则');
// 旧写法固定在本仓库里查，素材在工作树外时 git 报 is outside repository。
it('工作树外的素材：按它自己的仓库查；不在仓库里就不查；没忽略仍判失败', () => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'focus-host-'));
  try {
    const host = dir => { fs.mkdirSync(path.join(tmp, dir), { recursive: true }); return path.join(tmp, dir, '宿主入口.local.json'); };
    const plain = host('plain'), ignored = host('ignored'), exposed = host('exposed');
    for (const repo of ['ignored', 'exposed']) execFileSync('git', ['init', '-q'], { cwd: path.join(tmp, repo), stdio: 'pipe' });
    fs.writeFileSync(path.join(tmp, 'ignored/.gitignore'), '*.local.json\n');
    fs.writeFileSync(path.join(tmp, 'exposed/.gitignore'), '!*.local.json\n');
    assert.equal(checkHostIgnored(plain), false);
    assert.equal(checkHostIgnored(ignored), true);
    assert.throws(() => checkHostIgnored(exposed));
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

console.log('配置');
it(`natsume.lua 的桌面包指到 ${VER}（#280 返场起）`, () => {
  const rel = lua.match(/^\s*modulePack\s*=\s*"([^"]+)"/m)?.[1];
  assert.equal(rel, `美术工作区/outputs/桌面骨骼包/${VER}/宿主入口.local.json`);
});
it('shell.json study 的回话姿势、姿势名称是专注陪伴（不是 0.3.16 的捧沙漏）', () => {
  const st = shell.stateMachine?.state?.study;                      // shell.json：状态机.状态.<标识>
  assert(st, 'shell.json 里没有 study 状态');
  assert.equal(st.replyPose, POSE);
  assert.equal(st.poseNames, POSE);
});
it('shell.json「姿势内动作」：专注陪伴 → 专注翻页、专注换重心；专注完成不在表里（播完回候命）', () => {
  assert.deepEqual(shell.poseActions?.[POSE], ['专注翻页', '专注换重心']);
  assert(!shell.poseActions[POSE].includes('专注完成'));
});
it('enabled.json：姿势有专注陪伴，动作有三个专注动作，「日常」「窗口上」里都没有', () => {
  assert(E.poses.includes(POSE), '姿势没启用专注陪伴');
  for (const n of ACTIONS) {
    assert(E.actions.includes(n), '动作没启用 ' + n);
    assert(!E.daily.includes(n) && !E.onWindow.includes(n), n + ' 不该进日常 / 窗口上（首帧是专注停住，从候命播会冒出道具）');
  }
});
it(`三个专注动作在 natsume.lua 的 FOCUS_ONLY 里；组装后的 ${VER} 宿主由 git 忽略`, () => {
  const line = lua.match(/^local FOCUS_ONLY = \{([^\n]*)\}/m)?.[1] ?? '';
  for (const n of ACTIONS) assert(line.includes('["' + n + '"] = true'), 'FOCUS_ONLY 缺 ' + n);
  // 本仓库里的宿主入口路径总要被忽略，和用哪份素材无关。
  const rel = path.join('美术工作区/outputs/桌面骨骼包', VER, '宿主入口.local.json');
  execFileSync('git', ['check-ignore', '-q', '--', rel], { cwd: app });
  const assets = process.env.NATSUME_ASSETS_ROOT;
  if (assets && !checkHostIgnored(path.join(assets, rel))) console.log('  外部素材不在 git 工作树里：' + assets);
});
it('shell.json「返场段」：专注陪伴 → 姿势.专注陪伴.返场（#280：被叫、被点、被拎起后回来不重翻沙漏）', () => {
  assert.deepEqual(shell.returnSegments, { [POSE]: RETURN });
});

console.log('真包');
let source;
if (process.env.ZHIMO_WHITEBOX === '1' && !process.env.NATSUME_PACK && !process.env.NATSUME_ASSETS_ROOT) {
  console.log('  跳过真包：白盒未指定素材');
} else {
  try { source = require('./installed-pack.cjs')(); } catch (e) {
    if (/Git LFS 指针|缺少桌面动作包/.test(e.message)) console.log('  跳过：' + e.message);
    else throw e;
  }
}
if (source) {
  const raw = fs.readFileSync(source);
  const data = JSON.parse(raw.toString('utf8'));
  const set = data.动作集, anim = data.骨骼包.动画;
  const has = c => typeof c === 'string' && !!anim[c];
  it('包和同目录交付登记的 SHA-256 一致', () => {
    const reg = JSON.parse(read(path.join(path.dirname(source), '交付登记.json')));
    const sha = crypto.createHash('sha256').update(raw).digest('hex');
    assert.equal(sha, reg.SHA256[path.basename(source)]);
  });
  it('专注陪伴的进入 / 停住 / 退出都在包里；shell.json 姿势内动作的每个动作都给姿势登记了从姿势段、段在包里', () => {
    for (const k of ['进入', '停住', '退出']) assert(has(set.姿势?.[POSE]?.[k]), '专注陪伴缺' + k);
    for (const [pose, list] of Object.entries(shell.poseActions || {})) {
      for (const n of list) {
        const clip = set.动作?.[n]?.从姿势?.[pose];
        assert(has(clip), `${n} 没有从姿势「${pose}」的段，或段不在包里：${clip}`);
      }
    }
  });
  it('专注完成从专注陪伴有段（Lua 到点先播它）', () => {
    assert(has(set.动作?.专注完成?.从姿势?.[POSE]), '专注完成缺从姿势.专注陪伴');
  });
  it('shell.json 返场段声明的段都在包里（#280；0.3.17 没有 姿势.专注陪伴.返场）', () => {
    assert(has(RETURN), '包里没有 ' + RETURN);
    for (const [pose, clip] of Object.entries(shell.returnSegments || {})) assert(has(clip), `shell.json 返场段.${pose} = ${clip} 不在包里`);
  });
  it('返场段的取消接续是原轨反向（返场中被叫、拎起倒着回候命）', () => {
    assert.equal(set.取消接续?.[RETURN]?.方式, '原轨反向');
  });
  it('取消接续：专注停住、翻页段、换重心段都指到包里的 姿势.专注陪伴.取消退出（被叫、拎起先收道具）', () => {
    const clips = [set.姿势[POSE].停住, set.动作.专注翻页.从姿势[POSE], set.动作.专注换重心.从姿势[POSE]];
    for (const c of clips) assert.equal(set.取消接续?.[c]?.段, '姿势.专注陪伴.取消退出', c + ' 的取消接续');
    assert(has('姿势.专注陪伴.取消退出'), '包里没有取消退出段');
  });
}

console.log(`\n${pass} 过，${fail} 失败`);
process.exit(fail ? 1 : 0);

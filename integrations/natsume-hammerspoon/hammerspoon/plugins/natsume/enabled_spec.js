// enabled.json、feedback-table.json 对得上（11-12 美术检验后加）：日常 / 窗口上 ⊂ 动作；反馈表每条的动作都启用了；
// 桌面互动、夏目核心发的系统事件触发名在反馈表里都有；没过检验的（宿主接管）没进名单。
// 正式单入口包的断言见 启用素材_spec.js。两份一起跑：sh test/run.sh 启用
'use strict';
const fs = require('fs'), path = require('path');
const dir = __dirname;
const E = JSON.parse(fs.readFileSync(path.join(dir, 'enabled.json'), 'utf8'));
const F = JSON.parse(fs.readFileSync(path.join(dir, 'feedback-table.json'), 'utf8')).feedback;
let pass = 0, fail = 0;
const it = (name, fn) => { try { fn(); pass++; console.log('  ✓ ' + name) } catch (e) { fail++; console.log('  ✗ ' + name + '\n      ' + e.message) } };
const must = (c, m) => { if (!c) throw new Error(m) };

it('日常、窗口上的都在「动作」里；姿势有候命', () => {
  for (const k of ['daily', 'onWindow']) for (const n of E[k]) must(E.actions.includes(n), k + ' 里的 ' + n + ' 不在动作里');
  must(E.poses.includes('候命'), '没有候命');
});
it('反馈表每条的动作都启用了（被拎起是姿势，走交互「牵光标」）', () => {
  for (const [名, v] of Object.entries(F)) for (const n of v.actions) must(E.actions.includes(n) || (n === '被拎起' && E.poses.includes(n)), 名 + ' 的 ' + n + ' 没启用');
});
it('发出去的系统事件触发名反馈表里都有', () => {
  const 有 = new Set(Object.values(F).map(v => v.trigger && v.trigger.feedback).filter(Boolean));
  for (const t of ['download', 'plugRed', 'plugGreen', 'watch', 'hourglass', 'unmute', 'copied', 'pasted', 'saved',
    'volUpLow', 'volUpMid', 'volUpHigh', 'volDownLow', 'volDownMid', 'volDownHigh', 'screenDim', 'screenBright', 'netDown', 'netUp', 'undoLeft', 'undoRight', 'pourTea']) must(有.has(t), '反馈表缺 ' + t);
});
it('没过检验的没进名单；截图接回截图完成（0.3.10 截图能快速退出）', () => {
  for (const n of ['粘贴成功_宿主接管']) must(!E.actions.includes(n), n + ' 进了名单');
  must(Object.values(F).some(v => v.trigger && v.trigger.feedback === 'screenshot' && v.actions.includes('截图完成')), '截图没接截图完成');
});
// #171 第 3 组（11-30）：⌘空格呼出只抬眼等选择（react listen 带 quiet），「正式提裙礼留给主动叫她和打招呼」；办成了点一次头
it('手动呼出不行正式礼、只抬眼；办成了走「办成了」点头', () => {
  const config = fs.readFileSync(path.join(dir, 'natsume.lua'), 'utf8');
  must(!/^\s*launcherBow\s*=/m.test(config), '配置里还有 launcherBow（呼出行礼）');
  const glance = (config.match(/local function launcherGlance\(\)[\s\S]*?\nend\n/) || [])[0];
  must(glance && /M\.react\("listen", nil, \{ quiet = true \}\)/.test(glance) && !/gesture/.test(glance), '呼出应只发 react listen 带 quiet、不发 gesture');
  const ok = F['succeeded'];
  must(ok && ok.trigger && ok.trigger.react === 'success' && ok.actions.includes('点头') && E.actions.includes('点头'), '办成了（react success）应接已启用的点头');
});
it('R08 正式屈膝礼「示意」留着给主动召唤：不进日常', () => {
  const name = '示意';
  must(E.actions.includes(name), '示意没启用');
  must(!E.daily.includes(name), '正式礼应留给主动召唤');
});
console.log(`\n${pass} 过，${fail} 失败`);
process.exit(fail ? 1 : 0);

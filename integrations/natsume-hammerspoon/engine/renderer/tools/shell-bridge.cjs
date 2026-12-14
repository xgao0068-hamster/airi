'use strict';
// 外壳桥（去网页验收）：Node 充当 Lua，按 natsume.lua 外壳模式的格式（native.lua / shellwin.lua）驱动 `natsume-render --socket … --shell`，
// 实时跑一遍核心对照用的指令序列（core/compare/shell-reference.js script 接口检查），记下渲染器发回的全部消息，
// 再和参考端（宿主页原文在 Node 假 DOM 里跑同一序列，shell-reference.js run）发给 Lua 的消息逐条比。
//
// 和 Lua 一样的地方：连上依次发 load（带外壳.json）、install（启用名单、反馈表原文）、排着的 natsume（setScale 2、setDouble 400、
// world、side）、window（夏目窗口本身）；收到 bubble 就照 natsume.lua 的算法改窗口大小再发 window。
// 不一样的地方：参考端是虚拟时钟（每步 1/60 秒、Date 固定），这里是真时钟，所以只比「发了什么」不比「哪一毫秒发的」：
//   去掉 pos（走路每帧一条，条数跟帧时序走），其余按次序比（LCS），bubble 只比开 / 收（尺寸参考端是替身排版），数值保留两位。
// 输入（click / rightClick / down / wheel）和减弱动态用测试消息 {"type":"test"} 注入（真鼠标另测）。
// 窗口放在屏幕外（x = -4000），不在用户桌面上出现。
// 用法：node shell-bridge.cjs <输出目录> <动作包（单入口）> [序列=接口检查|随机 种子]
const fs = require('fs'), path = require('path'), net = require('net'), { spawn, execFileSync } = require('child_process');
const [出, 包, 序列 = '接口检查', 种子 = '1'] = process.argv.slice(2);
if (!出 || !包) { console.error('用法：node shell-bridge.cjs <输出目录> <动作包> [接口检查|随机 种子]'); process.exit(2) }
fs.mkdirSync(出, { recursive: true });
const 核心 = path.resolve(__dirname, '../../core'), 插件 = path.resolve(__dirname, '../../../hammerspoon/plugins/natsume');
const 渲染器 = path.resolve(__dirname, '../target/release/natsume-render');
const 外壳配置 = path.join(核心, 'shell.json');
const 参考 = path.join(核心, 'compare/shell-reference.js');

// 1 序列和参考端
const 脚本 = path.join(出, `${序列}.json`), 参考日志 = path.join(出, `js-${序列}.json`);
execFileSync('node', [参考, 'script', 脚本, 序列, 种子], { stdio: 'ignore' });
console.log('参考端跑序列（宿主页原文、虚拟时钟）…');
execFileSync('node', [参考, 'run', 包, 脚本, 参考日志], { stdio: 'ignore', maxBuffer: 1 << 28 });
const script = JSON.parse(fs.readFileSync(脚本, 'utf8'));

// 2 渲染器
const 启用原 = JSON.parse(fs.readFileSync(path.join(插件, 'enabled.json'), 'utf8'));
const 名单 = { actions: 启用原.actions || [], poses: 启用原.poses || [], interactions: 启用原.interactions || [] };
// 一行一条消息：原文里的换行要去掉（JS 往返保留空对象 {}，同 Lua 发原文的用意）
const 反馈表 = JSON.stringify(JSON.parse(fs.readFileSync(path.join(插件, 'feedback-table.json'), 'utf8')));
const SOCK = '/tmp/natsume-render-外壳桥-' + process.pid + '.sock';
// 随机数用和参考端一样的两条 LCG（眨眼时刻对得上；眨眼会让页面重报一次，影响 settled 什么时候发）
const child = spawn(渲染器, ['--socket', SOCK, '--shell'], { stdio: ['ignore', 'ignore', 'pipe'], env: { ...process.env, NATSUME_SHELL_LCG: '1' } });
const 日志 = []; child.stderr.on('data', d => 日志.push(String(d).trim()));
const 收 = [];       // {t, m}
let sock, buf = '', t0 = null, 轮次 = 0, k = 2, 泡 = { w: 0, h: 0 };
const 写 = o => sock.write((typeof o === 'string' ? o : JSON.stringify(o)) + '\n');
// natsume.lua 的窗口：人物框 118×141·k，气泡开着时上面再加 泡距 + 气泡高，宽取两者大的；放在屏幕外
const 窗 = () => { const bw = 118 * k, bh = 141 * k, on = 泡.h > 0; return { type: 'window', x: -4000, y: 200, w: Math.max(bw, on ? 泡.w : 0), h: bh + (on ? 8 + 泡.h : 0), level: 3 } };
const 等 = ms => new Promise(r => setTimeout(r, ms));

function 收到(m) {
  收.push({ t: t0 === null ? 0 : Date.now() - t0, m });
  if (m.type === 'state' && typeof m.会话轮次 === 'number') 轮次 = m.会话轮次;
  if (m.type === 'bubble') { 泡 = { w: m.w, h: m.h }; 写(窗()) }
}

(async () => {
  for (let i = 0; i < 100 && !fs.existsSync(SOCK); i++) await 等(100);
  sock = net.createConnection(SOCK);
  await new Promise(r => sock.once('connect', r));
  sock.on('data', d => { buf += d; let i; while ((i = buf.indexOf('\n')) >= 0) { const l = buf.slice(0, i); buf = buf.slice(i + 1); try { 收到(JSON.parse(l)) } catch (e) { 日志.push('看不懂 ' + l.slice(0, 100)) } } });
  写({ type: 'load', pack: path.resolve(包), shell: 外壳配置 });
  写('{"type":"install","enabled":' + JSON.stringify(名单) + ',"feedbackTable":' + 反馈表 + '}');
  // 同 shell-reference.js / shell_check：setScale 2、setDouble 400、world、side
  for (const [fn, arg] of [['setScale', { k: 2 }], ['setDouble', { ms: 400 }], ['world', { w: 700, x: 300 }], ['side', { left: false }]]) 写({ type: 'natsume', fn, arg });
  写(窗());
  for (let i = 0; i < 200 && !收.some(x => x.m.type === 'engine' && x.m.state === 'ready'); i++) await 等(50);
  if (!收.some(x => x.m.type === 'engine')) throw Error('渲染器没报 engine ready：' + 日志.slice(-5).join(' | ') + ' 收到：' + 收.map(x => JSON.stringify(x.m).slice(0, 120)).join(' / '));
  const 起 = 收.length;
  t0 = Date.now();
  console.log(`实时重放 ${script.ops.length} 条指令，约 ${Math.round(script.end / 1000)} 秒…`);
  for (const o of script.ops) {
    const d = t0 + o.at - Date.now(); if (d > 0) await 等(d);
    if (o.cmd) {
      let arg = o.arg === 'ENABLED' ? 名单 : JSON.parse(JSON.stringify(o.arg));
      if (arg && arg.payload && typeof arg.payload.turnId === 'string') arg.payload.turnId = arg.payload.turnId === 'CUR' ? 轮次 : 轮次 - 1;
      if (o.cmd === 'setScale' && arg && arg.k) { k = arg.k; 写({ type: 'natsume', fn: o.cmd, arg }); 写(窗()); continue }
      写({ type: 'natsume', fn: o.cmd, arg });
    } else if (o.input) 写({ type: 'test', input: o.input, y: o.y || 0, alt: !!o.alt, dy: o.dy || 0 });
    else if ('reduced' in o) 写({ type: 'test', reduced: o.reduced });
  }
  await 等(Math.max(0, t0 + script.end - Date.now()));
  写({ type: 'quit' });
  await 等(500);
  sock.destroy();

  // 3 比
  const 规 = m => {
    const c = { ...m };
    if (c.type === 'bubble') return c.h > 0 ? 'bubble 开' : 'bubble 收';
    for (const q in c) if (typeof c[q] === 'number') c[q] = Math.round(c[q] * 100) / 100;
    if (c.type === 'engine') return 'engine ' + c.state;
    return JSON.stringify(c);
  };
  const 要 = m => !['pos', 'state', 'ready', 'metrics', 'warn', 'status', 'cmdResult'].includes(m.type);
  const 参 = JSON.parse(fs.readFileSync(参考日志, 'utf8')).log.filter(x => x.kind === 'msg' && x.T > 0).map(x => x.msg).filter(要).map(规);
  const 原 = 收.slice(起).map(x => x.m).filter(要).map(规);
  // LCS
  const n = 参.length, m = 原.length, L = Array.from({ length: n + 1 }, () => new Int32Array(m + 1));
  for (let i = n - 1; i >= 0; i--) for (let j = m - 1; j >= 0; j--) L[i][j] = 参[i] === 原[j] ? L[i + 1][j + 1] + 1 : Math.max(L[i + 1][j], L[i][j + 1]);
  const 差 = []; let i = 0, j = 0;
  while (i < n || j < m) {
    if (i < n && j < m && 参[i] === 原[j]) { i++; j++ }
    else if (j < m && (i >= n || L[i][j + 1] >= L[i + 1][j])) 差.push('+ 原生多 ' + 原[j++]);
    else 差.push('− 参考有 ' + 参[i++]);
  }
  const 计 = a => a.reduce((c, x) => (c[x.split(/[ {"]/)[0] || x] = 1, c), {});
  const 型 = l => l.map(x => x.startsWith('{') ? JSON.parse(x).type : x.split(' ')[0]).reduce((c, x) => (c[x] = (c[x] || 0) + 1, c), {});
  const 结果 = { 序列, 参考条数: n, 原生条数: m, 一致: L[0][0], 不同: 差, 参考按类: 型(参), 原生按类: 型(原), pos: { 参考: JSON.parse(fs.readFileSync(参考日志, 'utf8')).log.filter(x => x.kind === 'msg' && x.msg.type === 'pos').length, 原生: 收.filter(x => x.m.type === 'pos').length }, 渲染器日志: 日志.slice(-30) };
  fs.writeFileSync(path.join(出, `外壳桥-${序列}.json`), JSON.stringify({ ...结果, 收: 收 }, null, 1));
  console.log(JSON.stringify({ 序列, 参考条数: n, 原生条数: m, 按次序一致: L[0][0] }));
  for (const d of 差.slice(0, 40)) console.log(d.slice(0, 200));
  void 计;
  process.exit(0);
})().catch(e => { console.error(e); console.error(日志.slice(-20).join('\n')); try { child.kill() } catch (_) {} process.exit(1) });

// 11-12 已退役：JS 参考引擎已删，ENGINE_DIR 的 index.js 现在转接到 WASM 包（也是 Rust），这里再比 JS 和 Rust 没有意义；以后只用 compare/regress.sh 和标准结果比。
// 外壳对照（JS 侧）：Node 里用假 DOM 跑真的 桌面宿主.html（页面状态机、旧挂载、回话框、输入、bubble.js），
// 再像 natsume.lua 那样装动作引擎（host-adapter.js，同步宿主），按脚本在固定步长的虚拟时钟上发 Lua 指令、输入事件，
// 记下发给 Lua 的全部消息、引擎帧描述和事件、每步的快照和页面状态。Rust 侧（src/bin/shell_check.rs）跑同一个脚本，逐条比。
// 用法：
//   node shell-reference.js config <输出.json>                    —— 从宿主页抽外壳配置（状态机2、正面姿势、手臂姿势值、布局常数）
//   node shell-reference.js script <输出.json> <接口检查|随机> [种子]
//   node shell-reference.js run <资源.json> <脚本.json> <日志.json>
// 时间规则（Rust 照这个做）：每步 T += 1000/60；一步里依次：到期的 setTimeout（按到期时刻、先后）→ 脚本里这一刻的指令 →
// requestAnimationFrame 回调（按登记先后）→ 记录。每个回调 / 指令之后跑完微任务。Date.now() = 基准 + T，performance.now() = T。
// 随机数：页面 Math.random（眨眼）一条 LCG(777)，下雨帧另一条，引擎 environment.random 一条 LCG(12345)。
'use strict';
const fs = require('fs'), path = require('path'), vm = require('vm');
const HOME = process.env.NATSUME_HOME || path.resolve(__dirname, '../../..');
const PAGE = process.env.NATSUME_PAGE || path.join(HOME, '语音助手/桌面宿主.html');
const PLUGIN = path.join(HOME, 'hammerspoon/plugins/natsume');   // enabled.json、feedback-table.json（运行时也用）
const REF = path.join(__dirname, 'reference-page');                          // host-adapter.js、bubble.js：11-12 去网页后挪到这里，只作对照
const ENGINE_DIR = path.join(HOME, 'hammerspoon/plugins/动作引擎');
const STEP = 1000 / 60;
// shell-patch.json：宿主页之外外壳要多认的（11-12 起：9 个新表情、几个状态的表情）。抽配置和跑参考端都先补进页面 DATA，
// 所以 shell.json = 页面 + 补丁，新行为照样逐条对照。新表情在页面的旧挂载里照 normal 的五官画（甲藏着，只为页面不报错）
const PATCH = JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'shell-patch.json'), 'utf8'));
function patchData(D) {
  const normal = D.M.表情.find(x => x.标识 === 'normal');
  for (const n of PATCH.新表情 || []) if (!D.M.表情.some(x => x.标识 === n)) D.M.表情.push({...JSON.parse(JSON.stringify(normal)), 标识: n});
  for (const [k, e] of Object.entries(PATCH.状态表情 || {})) if (D.SM.状态[k]) D.SM.状态[k].表情 = e;
}
const SCALE = 2;

function lcg(seed) { let s = seed >>> 0; return () => { s = (Math.imul(s, 1664525) + 1013904223) >>> 0; return s / 4294967296; }; }
const pageScripts = () => [...fs.readFileSync(PAGE, 'utf8').matchAll(/<script>\n?([\s\S]*?)<\/script>/g)].map(m => m[1]);

// ---------------- 配置 ----------------
function config(out) {
  const s = pageScripts();
  const ctx = {};
  vm.createContext(ctx);
  vm.runInContext(s[0] + ';globalThis.DATA=DATA', ctx);
  patchData(ctx.DATA);
  for (let i = 1; i <= 5; i++) vm.runInContext(s[i], ctx);
  vm.runInContext('globalThis.A=NatsumeArmModel;globalThis.B=NatsumeBody', ctx);
  const {DATA: D} = ctx, M = D.M, W = D.W, SM = D.SM;
  const arm = new ctx.A(M.连续手臂), 尺寸 = W.显示框 || [110, 138];
  const body = new ctx.B(W, M, arm, SM.姿势边, {尺寸, 左: 0});
  const stand = W.朝向.front.站立帧, f = body.帧(stand);
  const html = fs.readFileSync(PAGE, 'utf8');
  const cfg = {
    状态机: SM,
    正面姿势: Object.keys(M.姿势).filter(p => M.姿势[p]?.朝向组 === 'front'),
    手臂姿势: Object.keys(M.连续手臂.姿势).map(k => [k, M.连续手臂.姿势[k]]),
    表情: M.表情.map(x => x.标识),
    站立帧: stand, 朝向: f.朝向, ...(f.承重脚 !== undefined ? {承重脚: f.承重脚} : {}),
    初始锚点x: body.B.锚点x,
    布局: {
      框宽: 尺寸[0], 框高: 尺寸[1] + (W.下安全边 || 0) + (W.上安全边 || 0), 下安全边: W.下安全边 || 0, 上安全边: W.上安全边 || 0,
      offX: body.offX, s: body.s, 甲根原: 548, 泡距: +html.match(/泡距=(\d+)/)[1], 泡宽: +html.match(/#bubble\{[^}]*width:(\d+)px/)[1],
    },
  };
  fs.writeFileSync(out, JSON.stringify(cfg, null, 1));
  console.log('外壳配置', out, '状态', Object.keys(SM.状态).length, '正面姿势', cfg.正面姿势.length, '手臂姿势', cfg.手臂姿势.length);
}

// ---------------- 脚本 ----------------
const LINES = ['……别闹。', '好了。', '窗口放左边了。', '这句话有点长，要换行看看气泡会不会变高一些。', '打开 Safari 了。', '第一行\n第二行', '到点了：交房租', '', 'https://example.com/a/very/long/url/that/keeps/going'];
function scriptCheck() {
  // 接口检查.js 的指令次序 + 页面自己的入口（react / turn / say / mouth / face / 气泡 / 输入）；等待都写成固定时长
  const ops = [], at = {t: 1000};
  const op = (o, wait = 0) => { ops.push({at: Math.round(at.t), ...o}); at.t += wait; };
  op({cmd: 'turn', arg: {event: 'listen_start'}}, 2500);
  op({cmd: 'turn', arg: {event: 'listen_end', payload: {turnId: 'CUR'}}}, 300); op({cmd: 'turn', arg: {event: 'task_started', payload: {turnId: 'CUR'}}}, 3000);
  op({cmd: 'turn', arg: {event: 'reply_ready', payload: {turnId: 'CUR'}}}, 4000);
  op({cmd: 'turn', arg: {event: 'reply_end', payload: {turnId: 'CUR'}}}, 2000);
  op({cmd: 'turn', arg: {event: 'task_ok', payload: {turnId: 'OLD'}}}, 500);
  op({cmd: 'react', arg: {kind: 'success', text: '打开 Safari 了。'}}, 600); op({cmd: 'holdBubble', arg: {ms: 2500}}, 1500); op({cmd: 'releaseBubble', arg: {}}, 2000);
  op({cmd: 'react', arg: {kind: 'cancel'}}, 2000);
  op({cmd: 'react', arg: {kind: 'listen'}}, 1800); op({cmd: 'react', arg: {kind: 'cancel'}}, 2500);
  op({cmd: 'react', arg: {kind: 'listen', quiet: true}}, 1500); op({cmd: 'react', arg: {kind: 'cancel'}}, 2500);
  op({cmd: 'say', arg: {text: '……别闹。', hold: 2500}}, 800); op({cmd: 'mouth', arg: {text: '……别闹。'}}, 2500);
  op({cmd: 'face', arg: {expr: 'smile'}}, 1000); op({cmd: 'react', arg: {kind: 'touch'}}, 3500); op({cmd: 'face', arg: {expr: false}}, 300);
  // 11-12 新表情（shell-patch.json）：没听懂 → confused、做不到 → wry、被夸 → flustered；聊天 / 桌面互动换新表情、还原
  op({cmd: 'react', arg: {kind: 'unclear'}}, 2500); op({cmd: 'react', arg: {kind: 'failure'}}, 2500); op({cmd: 'react', arg: {kind: 'praise'}}, 3500);
  op({cmd: 'face', arg: {expr: 'teasing'}}, 1000); op({cmd: 'face', arg: {expr: 'laughing'}}, 1000); op({cmd: 'face', arg: {expr: false}}, 300);
  op({cmd: 'gesture', arg: {kind: '点头'}}, 8000);
  op({cmd: 'gesture', arg: {kind: '倒茶'}}, 500);
  op({cmd: '试动作', arg: {name: '倒茶'}}, 10000);
  op({cmd: 'feedback', arg: {name: 'readPaper'}}, 10300);
  op({cmd: 'gesture', arg: {kind: '捂嘴笑'}}, 600); op({cmd: 'place', arg: {x: 300}}, 1300);
  op({cmd: 'setEnabled', arg: {动作: [], 姿势: [], 交互: []}}); op({cmd: 'gesture', arg: {kind: '捂嘴笑'}}, 500); op({cmd: 'setEnabled', arg: 'ENABLED'});
  for (const dir of ['right', 'left']) {
    op({cmd: 'react', arg: {kind: 'cancel'}}, 4300);
    op({cmd: 'walk', arg: {dir, ms: 2500}}, 9000);
    op({cmd: 'walk', arg: {dir: dir === 'right' ? 'left' : 'right', ms: 20000}}, 1500); op({cmd: 'stopWalk', arg: {}}, 4000);
    if (dir === 'right') { op({cmd: 'react', arg: {kind: 'cancel'}}, 4300); op({cmd: 'walk', arg: {dir, ms: 20000}}, 1200); op({cmd: 'react', arg: {kind: 'listen'}}, 4300); }
  }
  op({cmd: 'react', arg: {kind: 'cancel'}}, 4300); op({reduced: true}, 200); op({cmd: 'walk', arg: {dir: 'right', ms: 2000}}, 800);
  op({cmd: 'react', arg: {kind: 'success'}}, 2000); op({reduced: false}, 300);
  for (const side of ['right', 'left']) {
    op({cmd: 'react', arg: {kind: 'cancel'}}, 4300); op({cmd: 'setInteraction', arg: {name: '躲边', on: true}});
    op({cmd: 'world', arg: {w: 700, x: 300}}, 300); op({cmd: 'edge', arg: {on: true, side}}, 100); op({cmd: 'edgeGo', arg: {}}, 8000);
    op({cmd: 'edgePeek', arg: {on: true}}, 600); op({cmd: 'edgePeek', arg: {on: false}}, 900); op({cmd: 'edgePeek', arg: {on: true}}, 400);   // 11-12 探头
    op({cmd: 'edge', arg: {on: false}}, 5000); op({cmd: 'edge', arg: {on: true, side}}, 100); op({cmd: 'edgeGo', arg: {}}, 1000); op({cmd: 'edge', arg: {on: false}}, 5000);
  }
  op({cmd: 'setInteraction', arg: {name: '躲边', on: false}}); op({cmd: 'world', arg: {w: 700, x: 300}}, 300);
  op({cmd: 'react', arg: {kind: 'cancel'}}, 4300); op({cmd: 'setInteraction', arg: {name: '扶边坐', on: true}}); op({cmd: 'sit', arg: {on: true}}, 100);
  op({cmd: 'sitGo', arg: {}}, 2500); op({cmd: 'sit', arg: {on: false}}, 5000); op({cmd: 'sitDone', arg: {}}); op({cmd: 'setInteraction', arg: {name: '扶边坐', on: false}});
  op({cmd: 'react', arg: {kind: 'cancel'}}, 4300); op({cmd: 'setInteraction', arg: {name: '牵光标', on: true}}); op({cmd: 'lead', arg: {on: true}}, 3000);
  op({cmd: 'lead', arg: {on: false}}, 1500); op({cmd: 'land', arg: {}}, 4000);
  // 11-12 拖动要马上有动作：托腮时加速牵光标（lead speed / prepSpeed）
  op({cmd: 'react', arg: {kind: 'idle'}}, 3000); op({cmd: 'lead', arg: {on: true, speed: 5, prepSpeed: 3}}, 1200); op({cmd: 'lead', arg: {on: false}}, 600); op({cmd: 'land', arg: {}}, 3000);
  // 11-12 拖动快路（lead blendMs）：托腮时从当前画面缓过去接被拎起
  op({cmd: 'react', arg: {kind: 'idle'}}, 3000); op({cmd: 'lead', arg: {on: true, speed: 8, blendMs: 80, prepSpeed: 3}}, 1000); op({cmd: 'lead', arg: {on: false}}, 600); op({cmd: 'land', arg: {}}, 3000);
  // 11-12 被叫快路（react listen / turn listen_start / 启动器 cancel 带 called）：倒茶、挥手、托腮中被叫；带非法参数的拒绝
  op({cmd: 'react', arg: {kind: 'cancel'}}, 2500); op({cmd: '试动作', arg: {name: '倒茶'}}, 1100); op({cmd: 'react', arg: {kind: 'listen', called: {blendMs: 80, speed: 8, poseSpeed: 4}}}, 1500); op({cmd: 'react', arg: {kind: 'cancel'}}, 2500);
  op({cmd: '试动作', arg: {name: '挥手'}}, 600); op({cmd: 'turn', arg: {event: 'listen_start', called: {blendMs: 80, speed: 8, poseSpeed: 4}}}, 1500); op({cmd: 'turn', arg: {event: 'cancel'}}, 2500);
  op({cmd: 'react', arg: {kind: 'idle'}}, 3000); op({cmd: 'react', arg: {kind: 'cancel', called: {blendMs: 80, speed: 8}}}); op({cmd: 'gesture', arg: {kind: '提裙边', speed: 1.5, prepSpeed: 3}}, 3000);
  op({cmd: 'react', arg: {kind: 'listen', called: {blendMs: 80, speed: 8, poseSpeed: 4}}}, 1500); op({cmd: 'react', arg: {kind: 'listen', called: {speed: -1}}}, 300); op({cmd: 'react', arg: {kind: 'cancel'}}, 2500);
  op({cmd: 'setInteraction', arg: {name: '牵光标', on: false}});
  op({cmd: 'react', arg: {kind: 'cancel'}}, 4300); op({cmd: 'air', arg: {on: true, 直接: true}}, 1400); op({cmd: 'air', arg: {on: false}}, 4000);
  op({cmd: 'gesture', arg: {kind: '捧电子钟'}}, 6000);
  // 11-12 启动器提裙礼：托腮时 react cancel 后马上发带倍速的动作（排着时状态机变化不冲掉）；礼中 react success 后的点头也不被冲掉；倍速参数不合法
  op({cmd: 'react', arg: {kind: 'idle'}}, 2000); op({cmd: 'react', arg: {kind: 'cancel'}}); op({cmd: 'gesture', arg: {kind: '提裙边', speed: 1.5, prepSpeed: 3}}, 3000);
  op({cmd: 'gesture', arg: {kind: '提裙边', speed: 1.5}}, 500); op({cmd: 'react', arg: {kind: 'success'}}, 4000);
  op({cmd: 'gesture', arg: {kind: '点头', speed: -1}}, 200); op({cmd: 'gesture', arg: {kind: '点头', prepSpeed: '快'}}, 200); op({cmd: 'gesture', arg: {kind: '点头', speed: 0.5}}, 3500);
  // 页面的其他入口和输入
  op({cmd: 'setDouble', arg: {ms: 300}}); op({input: 'click', y: 0.2}, 500); op({input: 'click', y: 0.7}, 100); op({input: 'click', y: 0.7}, 600);
  op({input: 'rightClick', y: 0.55}, 100); op({input: 'down'}, 100);
  op({input: 'wheel', alt: true, dy: -25}); op({input: 'wheel', alt: true, dy: -25}); op({input: 'wheel', alt: false, dy: 80}); op({input: 'wheel', alt: true, dy: 120}, 300);
  op({cmd: 'setBadge', arg: {n: 3}}); op({cmd: 'setHover', arg: {on: true}}); op({cmd: 'setWeather', arg: {kind: 'rain'}}, 2000); op({cmd: 'setBadge', arg: {n: 120}});
  op({cmd: 'setScale', arg: {k: 1.5}}, 500); op({cmd: 'side', arg: {left: true}}, 500); op({cmd: 'fade', arg: {to: 0, ms: 120}}, 200); op({cmd: 'fade', arg: {}}, 200);
  op({cmd: 'setWeather', arg: {kind: 'none'}}); op({cmd: 'setBadge', arg: {n: -1}}); op({cmd: 'setHover', arg: {on: false}}); op({cmd: 'setScale', arg: {k: SCALE}}); op({cmd: 'side', arg: {left: false}}, 500);
  op({cmd: 'say', arg: {text: '第一行\n第二行'}}, 400); op({cmd: 'holdBubble', arg: {ms: 5000}}, 3500); op({cmd: 'clearBubble', arg: {}}, 1000);
  op({cmd: 'turn', arg: {event: 'listen_start'}}, 1500); op({cmd: 'turn', arg: {event: 'recognition_failed', payload: {turnId: 'CUR'}}}, 3000);
  op({cmd: 'snapshot', arg: {}}); op({cmd: 'react', arg: {kind: 'idle'}}, 6000);
  return {kind: '接口检查', step: STEP, end: Math.round(at.t + 3000), ops};
}
function scriptRandom(seed) {
  const r = lcg(seed), pick = a => a[Math.floor(r() * a.length)];
  const gestures = ['点头', '歪头', '挥手', '鞠躬', '捂嘴笑', '叉腰', '提裙边', '低头看纸', '托腮', '倒茶', '捧电子钟', '碰光标左', '挡手别脸', '不存在'];
  const events = ['listen_start', 'listen_end', 'task_started', 'reply_ready', 'reply_end', 'task_ok', 'task_failed', 'confirm_needed', 'confirm_yes', 'confirm_no', 'recognition_failed', 'cancel', 'idle_chin', 'praise', 'touch', '不存在的事件'];
  const exprs = ['smile', 'happy', 'thinking', 'troubled', 'serious', 'surprised', 'sad', 'agreeing', 'dismissive', 'confused', '不存在', false];
  const ops = []; let t = 600;
  const n = 70 + Math.floor(r() * 50);
  for (let i = 0; i < n; i++) {
    t += Math.round(30 + r() * (r() < 0.35 ? 300 : 2600));
    const k = r();
    let o;
    if (k < 0.10) o = {cmd: 'gesture', arg: {kind: pick(gestures), ...(r() < 0.3 ? {speed: pick([0.75, 1.5, 2, 3, -1, '快'])} : {}), ...(r() < 0.3 ? {prepSpeed: pick([2, 3])} : {})}};
    else if (k < 0.16) o = {cmd: 'walk', arg: r() < 0.5 ? {dir: pick(['left', 'right']), ms: Math.round(r() * 4000)} : {dir: pick(['left', 'right']), to: Math.round(r() * 300 - 150), speed: pick([1, 1.5, 2])}};
    else if (k < 0.19) o = {cmd: 'stopWalk', arg: {}};
    else if (k < 0.31) o = {cmd: 'react', arg: {kind: pick(['success', 'failure', 'touch', 'praise', 'unclear', 'cancel', 'listen', 'idle', 'weird']), ...(r() < 0.4 ? {text: pick(LINES)} : {}), ...(r() < 0.2 ? {quiet: true} : {})}};
    else if (k < 0.45) o = {cmd: 'turn', arg: {event: pick(events), ...(r() < 0.85 ? {payload: {turnId: r() < 0.8 ? 'CUR' : 'OLD'}} : {})}};
    else if (k < 0.51) o = {cmd: 'say', arg: {text: pick(LINES), ...(r() < 0.6 ? {hold: Math.round(r() * 3000)} : {})}};
    else if (k < 0.55) o = {cmd: 'mouth', arg: {text: pick(LINES)}};
    else if (k < 0.58) o = {cmd: 'face', arg: {expr: pick(exprs)}};
    else if (k < 0.62) o = r() < 0.6 ? {cmd: 'holdBubble', arg: {ms: Math.round(r() * 4000)}} : {cmd: pick(['releaseBubble', 'clearBubble']), arg: {}};
    else if (k < 0.65) o = {cmd: 'feedback', arg: {name: pick(['wave', 'readPaper', 'screenshot', 'giggle', 'akimbo', 'bow', 'lifted'])}};
    else if (k < 0.68) o = {cmd: pick(['place', 'world']), arg: {x: Math.round(r() * 700 - 50), w: pick([700, 820, 400])}};
    else if (k < 0.70) o = {cmd: 'setInteraction', arg: {name: pick(['躲边', '牵光标', '扶边坐', '等你输入', '碰光标', '挡手']), on: r() < 0.6}};
    else if (k < 0.72) o = {cmd: 'edge', arg: r() < 0.6 ? {on: true, side: pick(['left', 'right'])} : {on: false}};
    else if (k < 0.73) o = {cmd: pick(['edgeGo', 'sitGo', 'sitDone', 'land', 'edgePeek']), arg: r() < 0.5 ? {} : {on: true}};
    else if (k < 0.75) o = {cmd: pick(['sit', 'lead']), arg: {on: r() < 0.6}};
    else if (k < 0.76) o = {cmd: 'air', arg: r() < 0.6 ? {on: true, 直接: r() < 0.5} : {on: false}};
    else if (k < 0.77) o = {cmd: '试姿势', arg: {name: r() < 0.3 ? null : pick(['托腮', '咖啡托盘', '核对账单', '等你输入'])}};
    else if (k < 0.85) o = r() < 0.75 ? {input: 'click', y: Math.round(r() * 1000) / 1000} : r() < 0.5 ? {input: 'rightClick', y: Math.round(r() * 1000) / 1000} : r() < 0.5 ? {input: 'down'} : {input: 'wheel', alt: r() < 0.8, dy: Math.round(r() * 120 - 60)};
    else if (k < 0.87) o = {cmd: 'setDouble', arg: {ms: pick([50, 250, 400, 600, 4000])}};
    else if (k < 0.89) o = {cmd: pick(['setBadge', 'setHover', 'setWeather']), arg: {n: pick([0, 1, 5, 120, -1]), on: r() < 0.5, kind: pick(['rain', 'none'])}};
    else if (k < 0.91) o = {cmd: pick(['setScale', 'side', 'fade']), arg: {k: pick([1, 1.5, 2, 2.5]), left: r() < 0.5, to: pick([0, 1, null]), ms: pick([120, 300])}};
    else if (k < 0.92) o = {reduced: r() < 0.4};
    else if (k < 0.93) o = {cmd: 'snapshot', arg: {}};
    else o = {cmd: pick(['react', 'turn']), arg: pick([{kind: 'listen', text: '……在呢，什么事？'}, {event: 'listen_start'}, {kind: 'cancel'}])};
    ops.push({at: t, ...o});
  }
  ops.push({at: t + 100, reduced: false});
  return {kind: '随机', seed, step: STEP, end: t + 12000, ops};
}

// ---------------- 假 DOM ----------------
const 测气泡 = text => {
  // 气泡尺寸的确定性替身（真尺寸由渲染器排版回填；这里只要求两边一样）：每行 19 个字，48 + 20 × 行数
  let lines = 0;
  for (const l of String(text).split('\n')) lines += Math.max(1, Math.ceil(Array.from(l).length / 19));
  return [340, 48 + 20 * lines];
};
function makeDom(env) {
  const mutated = el => { for (const o of el.__observers || []) o.__notify(); };
  class HTMLElement {
    get hidden() { return !!this.__hidden; }
    set hidden(v) { this.__hidden = !!v; }
  }
  const styleOf = el => new Proxy({}, {set(t, k, v) { const old = t[k]; t[k] = v; if (String(old ?? '') !== String(v ?? '')) mutated(el); return true; }});
  class El extends HTMLElement {
    constructor(tag, id) {
      super();
      this.tagName = tag; this.id = id || ''; this.children = []; this.parent = null; this.style = styleOf(this); this.dataset = {}; this.attrs = {};
      this.__listeners = {}; this.__classes = new Set(); this.width = 0; this.height = 0;
      const el = this;
      this.classList = {
        add: (...c) => { const n = el.__classes.size; c.forEach(x => el.__classes.add(x)); if (el.__classes.size !== n) mutated(el); },
        remove: (...c) => { let ch = false; c.forEach(x => { if (el.__classes.delete(x)) ch = true; }); if (ch) mutated(el); },
        toggle: (c, f) => { const has = el.__classes.has(c), want = f === undefined ? !has : !!f; if (want !== has) { want ? el.__classes.add(c) : el.__classes.delete(c); mutated(el); } return want; },
        contains: c => el.__classes.has(c),
      };
    }
    get className() { return [...this.__classes].join(' '); }
    set className(v) { this.__classes = new Set(String(v).split(/\s+/).filter(Boolean)); }
    get classes() { return this.__classes; }
    append(...xs) { for (const x of xs) if (x && typeof x === 'object') { x.parent = this; this.children.push(x); } }
    appendChild(x) { this.append(x); return x; }
    replaceChildren(...xs) { this.children = []; this.append(...xs); }
    remove() { if (this.parent) this.parent.children = this.parent.children.filter(c => c !== this); }
    get childNodes() { return [...this.children]; }
    setAttribute(k, v) { this.attrs[k] = String(v); if (k === 'class') this.className = v; }
    getAttribute(k) { return k === 'src' ? this.src ?? null : this.attrs[k] ?? null; }
    addEventListener(t, f) { (this.__listeners[t] = this.__listeners[t] || []).push(f); }
    removeEventListener() {}
    dispatch(t, e) { for (const f of this.__listeners[t] || []) f(e); }
    matches(sel) { return sel.split(',').some(s => (s = s.trim(), s.startsWith('.') ? this.__classes.has(s.slice(1)) : s.startsWith('#') ? this.id === s.slice(1) : this.tagName === s)); }
    querySelectorAll(sel) { const out = []; const walk = e => { for (const c of e.children) { if (c.matches(sel)) out.push(c); walk(c); } }; walk(this); return out; }
    querySelector(sel) { return this.querySelectorAll(sel)[0] || null; }
    set innerHTML(v) { this.children = []; this.__html = v; for (const m of String(v).matchAll(/class="([^"]+)"/g)) { const c = new El('div'); c.className = m[1]; this.append(c); } }
    get innerHTML() { return this.__html || ''; }
    get offsetWidth() { if (this.id === 'stage') return Math.round(parseFloat(this.style.width || '118')); if (this.id === 'cam') return 118; return 0; }
    get offsetTop() { return this.classes.has('nwm-stack') ? parseFloat(this.style.top || '0') : 0; }
    get offsetHeight() { if (this.classes.has('nwm-stack')) { const H = parseFloat(this.parent.style.height); return H - parseFloat(this.style.top || '0') - parseFloat(this.style.bottom || '0'); } return 0; }
    get clientWidth() { return this.offsetWidth; }
    get clientHeight() { return 141; }
    getBoundingClientRect() {
      if (this.id === 'cam') { const z = +this.style.zoom || 1; return {left: 0, top: 0, width: 118 * z, height: 141 * z, right: 118 * z, bottom: 141 * z}; }
      if (this.id === 'bubble') { const bt = this.querySelector('.bt'); const [w, h] = 测气泡(bt ? bt.textContent : ''); return {left: 0, top: 0, width: w, height: h, right: w, bottom: h}; }
      return {left: 0, top: 0, width: 0, height: 0, right: 0, bottom: 0};
    }
    getContext() { return new Proxy({}, {get: () => () => {}, set: () => true}); }
    decode() { return Promise.resolve(); }
  }
  const byId = {};
  const mk = (tag, id) => (byId[id] = new El(tag, id));
  const html = mk('html', '__html'), body = mk('body', '__body'), head = new El('head');
  const bubble = mk('div', 'bubble'), cam = mk('div', 'cam'), stage = mk('div', 'stage'), rain = mk('canvas', 'rain');
  bubble.hidden = true; rain.hidden = true; cam.append(stage); body.append(bubble, cam, rain);
  const document = {
    body, head, documentElement: html,
    getElementById: id => byId[id] || null,
    createElement: tag => new El(tag), createElementNS: (_, tag) => new El(tag),
  };
  return {document, HTMLElement, El, byId};
}

// ---------------- 运行 ----------------
async function run(resPath, scriptPath, outPath) {
  const script = JSON.parse(fs.readFileSync(scriptPath, 'utf8'));
  const log = [];
  let T = 0;
  const BASE = new Date(2026, 10, 12, 12, 34, 0).getTime();
  const RealDate = Date;
  globalThis.Date = class extends RealDate { constructor(...a) { if (a.length) super(...a); else super(BASE + T); } static now() { return BASE + T; } };
  globalThis.performance = {now: () => T};
  // 计时器（setTimeout）
  const timers = []; let tseq = 0;
  globalThis.setTimeout = (fn, ms) => { let d = Number(ms); d = Number.isFinite(d) ? Math.trunc(d) | 0 : 0; if (d < 0) d = 0; const id = ++tseq; timers.push({id, due: T + d, fn}); return id; };
  globalThis.clearTimeout = id => { const i = timers.findIndex(x => x.id === id); if (i >= 0) timers.splice(i, 1); };
  // requestAnimationFrame
  // 撤销的回调哪怕已经在这一帧要跑的一批里也不跑（同网页应用）
  let rafs = [], rseq = 0; const rafCancelled = new Set();
  globalThis.requestAnimationFrame = cb => { const id = ++rseq; rafs.push({id, cb}); return id; };
  globalThis.cancelAnimationFrame = id => { rafCancelled.add(id); rafs = rafs.filter(x => x.id !== id); };
  // 随机数
  const pageR = lcg(777), rainR = lcg(4242); let inRain = false;
  Math.random = () => inRain ? rainR() : pageR();
  const flush = () => new Promise(r => setImmediate(r));
  const dom = makeDom();
  Object.assign(globalThis, {window: globalThis, document: dom.document, HTMLElement: dom.HTMLElement, devicePixelRatio: 2, innerHeight: 400, Image: class { decode() { return Promise.resolve(); } }});
  const mm = {matches: false, media: '(prefers-reduced-motion: reduce)', __l: [], addEventListener(t, f) { this.__l.push(f); }, removeEventListener() {}};
  globalThis.matchMedia = () => mm;
  globalThis.getComputedStyle = el => ({position: 'absolute', zoom: el.style.zoom || '1', bottom: el.style.bottom || '149px', getPropertyValue: () => '#8fa294'});
  globalThis.MutationObserver = class { constructor(cb) { this.cb = cb; this.pending = false; } observe(el) { (el.__observers = el.__observers || []).push(this); } disconnect() {} __notify() { if (this.pending) return; this.pending = true; queueMicrotask(() => { this.pending = false; this.cb([]); }); } };
  globalThis.addEventListener = () => {}; globalThis.removeEventListener = () => {};
  const errors = [];
  console.error = (...a) => errors.push(a.map(String).join(' '));
  globalThis.webkit = {messageHandlers: {natsume: {postMessage: m => {
    m = JSON.parse(JSON.stringify(m));
    if (m.type === 'native') {
      const f = JSON.parse(m.line);
      if (f.type === 'clip') log.push({T, kind: 'clip', id: f.id, ms: f.clip.毫秒});
      else log.push({T, kind: 'frame', name: f.name, t: f.t, clip: f.clip, face: f.face, view: f.view});
    } else log.push({T, kind: 'msg', msg: m});
  }}}};
  // 页面
  pageScripts().forEach((s, i) => { vm.runInThisContext(s); if (i === 0) patchData(vm.runInThisContext('DATA')) });
  await flush();
  const G = src => vm.runInThisContext(src);
  // 像 natsume.lua 的就绪处理：按下监听、setScale、装引擎、气泡补丁、setDouble、world、side
  G("document.getElementById('cam').addEventListener('mousedown',e=>{if(e.button===0)window.webkit.messageHandlers.natsume.postMessage({type:'down'})})");
  window.natsume.setScale({k: SCALE});
  await flush();
  const E = require(path.join(ENGINE_DIR, 'index.js'));
  // 11-12 Rust 引擎的 world 不清悬空 / 牵光标覆盖（掉到 Dock 上要能播落地，见 host.rs world）；JS 参考引擎没改，这里按同样规则补上再对照
  {const w = E.HostEngine.prototype.world; E.HostEngine.prototype.world = function (o) { return ['air', 'lead'].includes(this.overlay) ? this.safe(() => true) : w.call(this, o) }}
  const er = lcg(12345);
  globalThis.NatsumeMotion = {...E, installHost: (h, c) => E.installHost(h, c, {environment: {now: () => T, clock: () => T, random: er}})};
  vm.runInThisContext(fs.readFileSync(path.join(REF, 'host-adapter.js'), 'utf8'));
  const raw = JSON.parse(fs.readFileSync(resPath, 'utf8'));
  const enabled = JSON.parse(fs.readFileSync(path.join(PLUGIN, 'enabled.json'), 'utf8')), feedback = JSON.parse(fs.readFileSync(path.join(PLUGIN, 'feedback-table.json'), 'utf8'));
  const 名单 = {动作: enabled.动作 || [], 姿势: enabled.姿势 || [], 交互: enabled.交互 || []};
  await window.__装引擎({清单: raw, 根: '', 启用: 名单, 反馈表: feedback, 外部渲染: true});
  await flush();
  const engine = window.动作引擎;
  const ev = engine.event;
  engine.event = function (e) { log.push({T, kind: 'event', e: JSON.parse(JSON.stringify(e))}); return ev.apply(this, arguments); };
  vm.runInThisContext('(' + fs.readFileSync(path.join(REF, 'bubble.js'), 'utf8') + ')()');
  window.natsume.setDouble({ms: 400});
  window.natsume.world({w: 700, x: 300});
  await flush();
  window.natsume.side({left: false});
  await flush();
  log.push({T, kind: 'init'});

  const cam = dom.byId.cam;
  let lastSnap = '', lastPage = '', lastState = '';
  const rec = () => {
    const s = {...api.快照(), 静: G('静')}; const {时间, ...rest} = s; const k = JSON.stringify(rest);
    if (k !== lastSnap) { lastSnap = k; log.push({T, kind: 'snap', s: JSON.parse(JSON.stringify(s))}); }
    const p = G(`({气泡: !泡.hidden, 句: 当前句, 覆盖, 静, 位, 已稳, 双击间隔, 等双击: !!等双击, 滚积, 角标: 泡.dataset.badge ?? null, 悬停: document.body.classList.contains('hover'),
      下雨: 雨.on, zoom: 镜.style.zoom, 左边: 镜.classList.contains('left'), 舞台: 台.style.width, 淡: document.body.style.opacity ?? null, 淡时: document.body.style.transition ?? null})`);
    const pk = JSON.stringify(p);
    if (pk !== lastPage) { lastPage = pk; log.push({T, kind: 'page', p: JSON.parse(pk)}); }
    const z = engine.接口状态(); const st = {活动: z.活动, 动作: z.动作, 姿势: z.姿势, 覆盖: z.覆盖, 播放中: z.播放中, 末因: z.末因}; const sk = JSON.stringify(st);
    if (sk !== lastState) { lastState = sk; log.push({T, kind: 'state', st}); }
  };
  rec();
  let i = 0;
  for (T = STEP; T <= script.end + 1e-9; T += STEP) {
    // 1 到期的 setTimeout
    for (;;) {
      let best = -1;
      for (let k = 0; k < timers.length; k++) if (timers[k].due <= T + 1e-9 && (best < 0 || timers[k].due < timers[best].due)) best = k;
      if (best < 0) break;
      const x = timers.splice(best, 1)[0];
      x.fn();
      await flush();
    }
    // 2 这一刻的指令
    while (i < script.ops.length && script.ops[i].at <= T + 1e-9) {
      const o = script.ops[i++];
      if (o.cmd) {
        let arg = o.arg === 'ENABLED' ? 名单 : JSON.parse(JSON.stringify(o.arg));
        if (arg && arg.payload && typeof arg.payload.turnId === 'string') arg.payload.turnId = arg.payload.turnId === 'CUR' ? api.快照().会话轮次 : api.快照().会话轮次 - 1;
        let ret;
        try {
          if (o.cmd === '试动作') ret = engine.试动作(arg.name);
          else if (o.cmd === '试姿势') ret = engine.试姿势(arg.name);
          else if (o.cmd === 'clearBubble') ret = G("typeof 回话框==='function'&&回话框('')");
          else ret = window.natsume[o.cmd](arg);
        } catch (e) { ret = 'THROW:' + e.message; }
        ret = ret === undefined ? null : JSON.parse(JSON.stringify(ret));
        await flush();
        log.push({T, kind: 'cmd', cmd: o.cmd, ret});
      } else if (o.input) {
        const h = cam.getBoundingClientRect().height, e = {clientY: o.y * h, button: 0, altKey: !!o.alt, deltaY: o.dy, preventDefault() {}};
        cam.dispatch({click: 'click', rightClick: 'contextmenu', down: 'mousedown', wheel: 'wheel'}[o.input], e);
        await flush();
        log.push({T, kind: 'input', input: o.input});
      } else if ('reduced' in o) {
        mm.matches = o.reduced;
        for (const f of mm.__l) f();
        await flush();
        log.push({T, kind: 'reduced', v: o.reduced});
      }
      await flush();
    }
    // 3 requestAnimationFrame
    const now = rafs; rafs = [];
    for (const x of now) {
      if (rafCancelled.has(x.id)) continue;
      inRain = x.cb.name === '下雨帧';
      x.cb(T);
      inRain = false;
      await flush();
    }
    rec();
  }
  fs.writeFileSync(outPath, JSON.stringify({kind: script.kind, base: BASE, log, errors}));
  console.log('JS 日志', log.length, '条', errors.length ? '页面报错 ' + errors.length : '');
}

const [mode, ...a] = process.argv.slice(2);
if (mode === 'config') config(a[0]);
else if (mode === 'script') {
  const s = a[1] === '随机' ? scriptRandom(+(a[2] || 1)) : scriptCheck();
  fs.writeFileSync(a[0], JSON.stringify(s, null, 1));
  console.log('脚本', s.kind, '指令', s.ops.length, '时长', s.end);
} else if (mode === 'run') run(a[0], a[1], a[2]).catch(e => { console.error = console.log; console.log(e); process.exit(1); });
else { console.log('用法见文件头'); process.exit(2); }

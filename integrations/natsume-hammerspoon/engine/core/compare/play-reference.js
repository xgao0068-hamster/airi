// 11-12 已退役：JS 参考引擎已删，ENGINE_DIR 的 index.js 现在转接到 WASM 包（也是 Rust），这里再比 JS 和 Rust 没有意义；以后只用 compare/regress.sh 和标准结果比。
// 播放调度对照（JS 侧）：Node 里装 HostEngine（外部渲染模式，假宿主），按脚本在固定步长的模拟时钟上发指令 / 状态变化，
// 每步记录播放状态，并记下宿主收到的全部回报、引擎事件、帧描述。Rust 侧（src/bin/play_check.rs）跑同一个脚本，逐项比。
// 用法：
//   node play-reference.js script <输出.json> <种类> [种子]      —— 生成脚本：种类 = 接口检查 | 随机
//   node play-reference.js run <资源.json> <脚本.json> <日志.json>
'use strict';
const fs = require('fs'), path = require('path');
const ENGINE_DIR = process.env.NATSUME_ENGINE_DIR || path.resolve(__dirname, '../../../hammerspoon/plugins/动作引擎');
const PLUGIN = path.resolve(ENGINE_DIR, '../natsume');
const STEP = 1000 / 60;

// 状态机配置（host-adapter.js 从 DATA.SM 换算出来的那张表的常用部分）
const SM = {状态: {idle: {姿势: '候命', 备用姿势: null}, listen: {姿势: '轻提裙边', 备用姿势: '候命'}, process: {姿势: '核对账单', 备用姿势: '候命'},
  speak: {姿势: '候命', 备用姿势: null}, coffee: {姿势: '咖啡托盘', 备用姿势: '候命'}, chin: {姿势: '托腮', 备用姿势: '候命'}}};
const FOOT = {x: 118 * 548 / 1075, y: 141};

// ---------------- 脚本 ----------------
function lcg(seed) { let s = seed >>> 0; return () => { s = (Math.imul(s, 1664525) + 1013904223) >>> 0; return s / 4294967296; }; }
function scriptCheck() {
  // 接口检查.js 的指令次序；「等到…」换成固定等待（足够长，让每步都走完）
  const ops = [], at = {t: 1500};
  const op = (o, wait = 0) => { ops.push({at: Math.round(at.t), ...o}); at.t += wait; };
  const snap = (状态, extra = {}) => ({snap: {状态, 阶段: '稳态', 表情: 'normal', 眼相: 'open', 口型: null, ...extra}});
  op({cmd: 'turn', arg: {event: 'listen_start'}}); op(snap('listen'), 4000);
  op({cmd: 'turn', arg: {event: 'listen_end'}}, 300); op({cmd: 'turn', arg: {event: 'task_started'}}); op(snap('process'), 5000);
  op({cmd: 'react', arg: {kind: 'cancel'}}); op(snap('idle'), 4300);
  op({cmd: 'gesture', arg: {kind: '点头'}}, 8000);
  op({cmd: 'gesture', arg: {kind: '倒茶'}}, 500);
  op({cmd: '试动作', arg: {name: '倒茶'}}, 10000);
  op({cmd: 'feedback', arg: {name: 'readPaper'}}, 10300);
  op({cmd: 'gesture', arg: {kind: '捂嘴笑'}}, 600); op({cmd: 'place', arg: {x: 600}}, 1300);
  op({cmd: 'setEnabled', arg: {动作: [], 姿势: [], 交互: []}}); op({cmd: 'gesture', arg: {kind: '捂嘴笑'}}, 500); op({cmd: 'setEnabled', arg: 'ENABLED'});
  for (const dir of ['right', 'left']) {
    op({cmd: 'react', arg: {kind: 'cancel'}}, 4300);
    op({cmd: 'walk', arg: {dir, ms: 2500}}, 9000);
    op({cmd: 'walk', arg: {dir: dir === 'right' ? 'left' : 'right', ms: 20000}}, 1500); op({cmd: 'stopWalk', arg: {}}, 4000);
    if (dir === 'right') { op({cmd: 'react', arg: {kind: 'cancel'}}, 4300); op({cmd: 'walk', arg: {dir, ms: 20000}}, 1200); op({cmd: 'react', arg: {kind: 'listen'}}); op(snap('listen'), 4000); op(snap('idle'), 300); }
  }
  op({cmd: 'react', arg: {kind: 'cancel'}}, 4300); op({reduced: true}, 200); op({cmd: 'walk', arg: {dir: 'right', ms: 2000}}, 800); op({reduced: false}, 300);
  for (const side of ['right', 'left']) {
    op({cmd: 'react', arg: {kind: 'cancel'}}, 4300); op({cmd: 'setInteraction', arg: {name: '躲边', on: true}});
    op({cmd: 'world', arg: {w: 1400, x: 600}}, 300); op({cmd: 'edge', arg: {on: true, side}}, 100); op({cmd: 'edgeGo', arg: {}}, 8000);
    // 11-12 探头：探出、缩回；缩回一半再探；探着头叫出来（从探头那一刻接着退出）
    op({cmd: 'edgePeek', arg: {on: true}}, 600); op({cmd: 'edgePeek', arg: {on: false}}, 600); op({cmd: 'edgePeek', arg: {on: true}}, 120); op({cmd: 'edgePeek', arg: {on: false}}, 100); op({cmd: 'edgePeek', arg: {on: true}}, 400);
    op({cmd: 'edge', arg: {on: false}}, 5000); op({cmd: 'edge', arg: {on: true, side}}, 100); op({cmd: 'edgeGo', arg: {}}, 1000); op({cmd: 'edge', arg: {on: false}}, 5000);
  }
  // 11-12 躲着、探着头时直接拖：从躲边接到被拎起
  for (const peek of [false, true]) {
    op({cmd: 'react', arg: {kind: 'cancel'}}, 4300); op({cmd: 'world', arg: {w: 1400, x: 600}}, 300); op({cmd: 'edge', arg: {on: true, side: 'right'}}, 100); op({cmd: 'edgeGo', arg: {}}, 8000);
    if (peek) op({cmd: 'edgePeek', arg: {on: true}}, 150);
    op({cmd: 'setInteraction', arg: {name: '牵光标', on: true}}); op({cmd: 'lead', arg: {on: true}}, 3000); op({cmd: 'lead', arg: {on: false}}, 1500); op({cmd: 'land', arg: {}}, 4000); op({cmd: 'setInteraction', arg: {name: '牵光标', on: false}});
  }
  op({cmd: 'setInteraction', arg: {name: '躲边', on: false}}); op({cmd: 'world', arg: {w: 1400, x: 600}}, 300);
  op({cmd: 'react', arg: {kind: 'cancel'}}, 4300); op({cmd: 'setInteraction', arg: {name: '扶边坐', on: true}}); op({cmd: 'sit', arg: {on: true}}, 100);
  op({cmd: 'sitGo', arg: {}}, 2500); op({cmd: 'sit', arg: {on: false}}, 5000); op({cmd: 'sitDone', arg: {}}); op({cmd: 'setInteraction', arg: {name: '扶边坐', on: false}});
  op({cmd: 'react', arg: {kind: 'cancel'}}, 4300); op({cmd: 'setInteraction', arg: {name: '牵光标', on: true}}); op({cmd: 'lead', arg: {on: true}}, 3000);
  op({cmd: 'lead', arg: {on: false}}, 1500); op({cmd: 'land', arg: {}}, 4000);
  // 11-12 拖动要马上有动作：托腮时、点头时加速牵光标（lead speed / prepSpeed；做动作时先按取消接续收掉）
  op({cmd: 'react', arg: {kind: 'idle'}}, 3000); op({cmd: 'lead', arg: {on: true, speed: 5, prepSpeed: 3}}, 1200); op({cmd: 'lead', arg: {on: false}}, 600); op({cmd: 'land', arg: {}}, 3000);
  op({cmd: 'gesture', arg: {kind: '点头'}}, 300); op({cmd: 'lead', arg: {on: true, speed: 5, prepSpeed: 3}}, 1200); op({cmd: 'lead', arg: {on: false}}, 600); op({cmd: 'land', arg: {}}, 3000);
  // 11-12 拖动快路（lead blendMs）：托腮、挥手、核对账单时从当前画面缓过去接被拎起；候命时照常
  op({cmd: 'react', arg: {kind: 'idle'}}, 3000); op({cmd: 'lead', arg: {on: true, speed: 8, blendMs: 80, prepSpeed: 3}}, 1000); op({cmd: 'lead', arg: {on: false}}, 600); op({cmd: 'land', arg: {}}, 3000);
  op({cmd: 'gesture', arg: {kind: '挥手'}}, 600); op({cmd: 'lead', arg: {on: true, speed: 8, blendMs: 80}}, 1000); op({cmd: 'lead', arg: {on: false}}, 600); op({cmd: 'land', arg: {}}, 3000);
  op({cmd: 'lead', arg: {on: true, speed: 8, blendMs: 80}}, 1000); op({cmd: 'lead', arg: {on: false}}, 600); op({cmd: 'land', arg: {}}, 3000);
  op({cmd: 'gesture', arg: {kind: '点头'}}, 300); op({cmd: 'lead', arg: {on: true, speed: 8, blendMs: 80}}, 50); op({cmd: 'lead', arg: {on: false}}, 600); op({cmd: 'land', arg: {}}, 3000);
  op({cmd: 'lead', arg: {on: true, speed: 0}}, 300); op({cmd: 'setInteraction', arg: {name: '牵光标', on: false}});
  // 11-12 被叫快路（react listen / turn listen_start / 启动器 cancel 带 called）：倒茶、挥手、托腮中被叫；带非法参数的拒绝
  op({cmd: 'react', arg: {kind: 'cancel'}}, 2500); op({cmd: '试动作', arg: {name: '倒茶'}}, 1100); op({cmd: 'react', arg: {kind: 'listen', called: {blendMs: 80, speed: 8, poseSpeed: 4}}}, 1500); op({cmd: 'react', arg: {kind: 'cancel'}}, 2500);
  op({cmd: '试动作', arg: {name: '挥手'}}, 600); op({cmd: 'turn', arg: {event: 'listen_start', called: {blendMs: 80, speed: 8, poseSpeed: 4}}}, 1500); op({cmd: 'turn', arg: {event: 'cancel'}}, 2500);
  op({cmd: 'react', arg: {kind: 'idle'}}, 3000); op({cmd: 'react', arg: {kind: 'cancel', called: {blendMs: 80, speed: 8}}}); op({cmd: 'gesture', arg: {kind: '提裙边', speed: 1.5, prepSpeed: 3}}, 3000);
  op({cmd: 'react', arg: {kind: 'listen', called: {blendMs: 80, speed: 8, poseSpeed: 4}}}, 1500); op({cmd: 'react', arg: {kind: 'listen', called: {speed: -1}}}, 300); op({cmd: 'react', arg: {kind: 'cancel'}}, 2500);
  op({cmd: 'react', arg: {kind: 'cancel'}}, 4300); op({cmd: 'air', arg: {on: true, 直接: true}}, 1400); op({cmd: 'air', arg: {on: false}}, 4000);
  op({cmd: 'gesture', arg: {kind: '捧电子钟'}}, 6000);
  // 11-12 普通动作扩框（坐下）：ready → gestureGo → 播完 out → gestureDone；播到一半来 react；ready 时就来 react（握手取消）
  op({cmd: 'gesture', arg: {kind: '坐下'}}, 100); op({cmd: 'gestureGo', arg: {}}, 5000); op({cmd: 'gestureDone', arg: {}}, 500);
  op({cmd: 'gesture', arg: {kind: '坐下'}}, 100); op({cmd: 'gestureGo', arg: {}}, 1500); op({cmd: 'react', arg: {kind: 'listen'}}, 4000); op({cmd: 'gestureDone', arg: {}}, 300);
  op({cmd: 'react', arg: {kind: 'cancel'}}, 4300); op({cmd: 'gesture', arg: {kind: '坐下'}}, 50); op({cmd: 'react', arg: {kind: 'cancel'}}, 50); op({cmd: 'gestureGo', arg: {}}, 100); op({cmd: 'gestureDone', arg: {}}, 500);
  // 11-12 启动器提裙礼：托腮时先回候命、马上发带倍速的动作；排着时状态机变（含眨眼）不冲掉；礼中 react 后的反馈动作也不被冲掉；倍速参数不合法
  op(snap('idle'), 2500); op({cmd: 'react', arg: {kind: 'cancel'}}); op(snap('idle', {阶段: '反应半拍', 目标: 'wait'}));
  op({cmd: 'gesture', arg: {kind: '提裙边', speed: 1.5, prepSpeed: 3}}, 100); op(snap('wait', {阶段: '姿势过渡', 目标: 'wait'}), 100);
  op(snap('wait', {眼相: 'closed'}), 100); op(snap('wait'), 2500);
  op({cmd: 'gesture', arg: {kind: '提裙边', speed: 1.5}}, 500); op({cmd: 'react', arg: {kind: 'success'}}); op(snap('success'), 3000); op(snap('wait'), 500);
  op({cmd: 'gesture', arg: {kind: '点头', speed: -1}}, 200); op({cmd: 'gesture', arg: {kind: '点头', prepSpeed: '快'}}, 200); op({cmd: 'gesture', arg: {kind: '点头', speed: 0.5}}, 3500);
  return {kind: '接口检查', step: STEP, end: Math.round(at.t + 2000), ops};
}
function scriptRandom(seed) {
  const r = lcg(seed), pick = a => a[Math.floor(r() * a.length)];
  const gestures = ['点头', '歪头', '挥手', '鞠躬', '捂嘴笑', '叉腰', '提裙边', '低头看纸', '往下看', '探头', '托腮', '截图完成', '倒茶', '捧电子钟', '碰光标左', '挡手别脸', '坐下', '不存在'];
  const states = ['idle', 'listen', 'process', 'speak', 'coffee', 'chin'], exprs = ['normal', 'smile', 'happy', 'thinking', 'troubled'];
  const ops = []; let t = 1000;
  const n = 60 + Math.floor(r() * 40);
  for (let i = 0; i < n; i++) {
    t += Math.round(50 + r() * (r() < 0.3 ? 200 : 2500));
    const k = r();
    let o;
    if (k < 0.18) o = {cmd: 'gesture', arg: {kind: pick(gestures), ...(r() < 0.3 ? {speed: pick([0.75, 1.5, 2, 3, -1, '快'])} : {}), ...(r() < 0.3 ? {prepSpeed: pick([2, 3])} : {})}};
    else if (k < 0.32) o = {cmd: 'walk', arg: r() < 0.5 ? {dir: pick(['left', 'right']), ms: Math.round(r() * 4000)} : {dir: pick(['left', 'right']), to: Math.round(r() * 300 - 150), speed: pick([1, 1.5, 2])}};
    else if (k < 0.38) o = {cmd: 'stopWalk', arg: {}};
    else if (k < 0.46) o = {cmd: 'react', arg: {kind: pick(['success', 'failure', 'touch', 'praise', 'unclear', 'cancel', 'listen'])}};
    else if (k < 0.54) o = {cmd: 'turn', arg: {event: pick(['listen_start', 'listen_end', 'task_started', 'task_ok', 'task_failed', 'recognition_failed'])}};
    else if (k < 0.58) o = {cmd: 'feedback', arg: {name: pick(['wave', 'readPaper', 'screenshot', 'giggle', 'akimbo', 'bow', 'lifted'])}};
    else if (k < 0.62) o = {cmd: pick(['place', 'world']), arg: {x: 600, w: 1400}};
    else if (k < 0.66) o = {cmd: 'setInteraction', arg: {name: pick(['躲边', '牵光标', '扶边坐', '等你输入', '碰光标', '挡手']), on: r() < 0.6}};
    else if (k < 0.70) o = {cmd: 'edge', arg: r() < 0.6 ? {on: true, side: pick(['left', 'right'])} : {on: false}};
    else if (k < 0.72) o = r() < 0.5 ? {cmd: 'edgeGo', arg: {}} : {cmd: 'edgePeek', arg: {on: r() < 0.6}};
    else if (k < 0.75) o = {cmd: 'sit', arg: {on: r() < 0.6}};
    else if (k < 0.77) o = {cmd: pick(['sitGo', 'sitDone', 'gestureGo', 'gestureDone']), arg: {}};
    else if (k < 0.80) o = {cmd: 'lead', arg: r() < 0.6 ? {on: true, ...(r() < 0.5 ? {speed: 5, prepSpeed: 3} : {})} : {on: false}};
    else if (k < 0.82) o = {cmd: 'land', arg: {}};
    else if (k < 0.85) o = {cmd: 'air', arg: r() < 0.6 ? {on: true, 直接: r() < 0.5, force: r() < 0.3} : {on: false}};
    else if (k < 0.87) o = {cmd: '试姿势', arg: {name: r() < 0.3 ? null : pick(['托腮', '咖啡托盘', '核对账单', '等你输入'])}};
    else if (k < 0.88) o = {reduced: r() < 0.5};
    else o = {snap: {状态: pick(states), 阶段: r() < 0.2 ? '过渡' : '稳态', 目标: pick(states), 表情: pick(exprs), 表情覆盖: r() < 0.2, 眼相: pick(['open', 'half', 'closed']), 口型: pick([null, 'closed', 'half', 'open']), 静: r() < 0.2}};
    ops.push({at: t, ...o});
  }
  ops.push({at: t + 100, reduced: false});
  return {kind: '随机', seed, step: STEP, end: t + 12000, ops};
}

// ---------------- 运行 ----------------
async function run(resPath, scriptPath, outPath) {
  const script = JSON.parse(fs.readFileSync(scriptPath, 'utf8'));
  // 固定本机时间（电子钟跟本机时间）：12:34
  const RealDate = Date;
  globalThis.Date = class extends RealDate { constructor(...a) { if (a.length) super(...a); else super(2026, 10, 12, 12, 34, 0); } static now() { return RealDate.now(); } };
  let T = 0;
  const rafs = [];
  globalThis.requestAnimationFrame = cb => { rafs.push(cb); return rafs.length; };
  globalThis.cancelAnimationFrame = () => {};
  globalThis.devicePixelRatio = 2;
  globalThis.document = {createElement: () => ({style: {}, setAttribute() {}, remove() {}})};
  const E = require(path.join(ENGINE_DIR, 'index.js'));
  // 11-12 Rust 引擎的 world 不清悬空 / 牵光标覆盖（掉到 Dock 上要能播落地，见 host.rs world）；JS 参考引擎没改，这里按同样规则补上再对照
  {const w = E.HostEngine.prototype.world; E.HostEngine.prototype.world = function (o) { return ['air', 'lead'].includes(this.overlay) ? this.safe(() => true) : w.call(this, o) }}
  const raw = JSON.parse(fs.readFileSync(resPath, 'utf8'));
  const enabled = JSON.parse(fs.readFileSync(path.join(PLUGIN, 'enabled.json'), 'utf8')), feedback = JSON.parse(fs.readFileSync(path.join(PLUGIN, 'feedback-table.json'), 'utf8'));
  const 名单 = {动作: enabled.动作 || [], 姿势: enabled.姿势 || [], 交互: enabled.交互 || []};
  const log = [];
  // 内部段原样记下（mount.js serializeClip 的写法），并在用到它的帧上记 JS 的姿态：Rust 直接解析这种写法后对照（play_check clips）
  const clipText = {}, clipSamples = [];
  let engineRef = null;
  let reduced = false, rootX = 600 + FOOT.x, winX = null, snapshot = {状态: 'idle', 阶段: '稳态', 表情: 'normal', 眼相: 'open', 口型: null};
  const rnd = lcg(12345);
  const host = {
    发: m => {
      if (m.type === 'native') {
        const f = JSON.parse(m.line);
        if (f.type === 'clip') clipText[f.id] = f.clip;
        if (f.type === 'frame' && f.clip && engineRef && clipSamples.filter(x => x.id === f.clip).length < 8) {
          // 帧描述是按播放器当前状态写的：当前内部段就是这个 id 的段（clipIds 是 WeakMap，不能反查）
          try {
            const m = engineRef.mount, obj = m.player.state.internalClip, pose = m.model.sample(f.name, f.t, f.face, obj);
            clipSamples.push({id: f.clip, name: f.name, t: f.t, face: f.face, world: Object.fromEntries(Object.entries(pose.world).map(([k, v]) => [k, Array.from(v)])),
              opacity: Object.fromEntries(Object.entries(pose.slots).map(([k, v]) => [k, v.opacity])), position: pose.position});
          } catch (e) { clipSamples.push({id: f.clip, error: e.message}); }
        }
        if (f.type === 'clip') log.push({T, kind: 'clip', id: f.id, ms: f.clip.毫秒, keys: Object.keys(f.clip).filter(k => ['源采样', '反向采样', '起始姿态', '继承表情'].includes(k)).sort()});
        else log.push({T, kind: 'frame', name: f.name, t: f.t, clip: f.clip, face: f.face, view: f.view});
      } else log.push({T, kind: 'msg', msg: m});
    },
    人物框: {appendChild() {}, querySelector: () => null}, 框宽: 118, 框高: 141,
    放窗(x) { x = Math.round(x * 100) / 100; if (winX !== x) { winX = x; host.发({type: 'pos', x}); } },
    窗位: () => winX == null ? rootX - FOOT.x : winX,
    放人(at) { rootX = at; },
    根位: () => rootX,
    舞台宽: () => 1400,
    脚底根: () => ({...FOOT}),
    下安全边: 0,
    快照: () => ({...snapshot}),
    状态机配置: SM,
    减弱动态: () => reduced,
    关呼吸() {},
  };
  const config = {清单: raw, 根: '', 启用: 名单, 反馈表: feedback, 外部渲染: true};
  const env = {now: () => T, clock: () => T, random: rnd};
  const flush = () => new Promise(r => setImmediate(r));
  const engine = await E.installHost(host, config, {environment: env});
  engineRef = engine;
  await flush();
  // 引擎事件（cue / loop / complete / walk / cancel）
  const ev = engine.event;
  engine.event = function (e) { log.push({T, kind: 'event', e: JSON.parse(JSON.stringify(e))}); return ev.apply(this, arguments); };
  let i = 0;
  const rec = () => {
    const m = engine.mount, p = m.player, s = p.state, r = m.runtime, st = engine.接口状态();
    log.push({T, kind: 'state', seg: s.name, t: s.t, clipMs: s.internalClip ? s.internalClip.毫秒 : null, loop: s.loop, rate: s.rate, running: p.running,
      world: p.worldPosition(), base: p.base, faceElapsed: p.faceElapsed, walk: !!p.sequence, logical: r.logical, phase: r.phase, pose: r.poseName,
      route: r.route.map(x => x.clip), pending: !!r.pending, overlay: engine.overlay, walking: !!engine.walking, cancel: r.activeCancel ? r.activeCancel.state : null,
      活动: st.活动, 动作: st.动作, 姿势: st.姿势, 播放中: st.播放中, 末因: st.末因, 根位: rootX});
  };
  for (; T <= script.end + 1e-9; T += script.step) {
    while (i < script.ops.length && script.ops[i].at <= T + 1e-9) {
      const o = script.ops[i++];
      if (o.cmd) {
        const arg = o.arg === 'ENABLED' ? 名单 : o.arg;
        let ret;
        try { ret = o.cmd === '试动作' ? engine.试动作(arg.name) : o.cmd === '试姿势' ? engine.试姿势(arg.name) : engine[o.cmd](arg); } catch (e) { ret = 'THROW:' + e.message; }
        log.push({T, kind: 'cmd', cmd: o.cmd, ret: ret === undefined ? null : ret, reason: engine.reason ?? null});
      } else if (o.snap) { snapshot = o.snap; engine.状态变化(host.快照()); log.push({T, kind: 'snap'}); }
      else if ('reduced' in o) reduced = o.reduced;
      await flush();
    }
    const now = rafs.splice(0);
    for (const cb of now) cb(T);
    await flush();
    rec();
  }
  fs.writeFileSync(outPath, JSON.stringify({kind: script.kind, steps: Math.round(script.end / script.step), log}));
  fs.writeFileSync(outPath.replace(/\.json$/, '') + '.内部段.json', JSON.stringify({clips: clipText, samples: clipSamples}));
  console.log('JS 日志', log.length, '条');
}

const [mode, ...a] = process.argv.slice(2);
if (mode === 'script') {
  const s = a[1] === '随机' ? scriptRandom(+(a[2] || 1)) : scriptCheck();
  fs.writeFileSync(a[0], JSON.stringify(s, null, 1));
  console.log('脚本', s.kind, '指令', s.ops.length, '时长', s.end);
} else if (mode === 'run') run(a[0], a[1], a[2]).catch(e => { console.error(e); process.exit(1); });
else { console.error('用法见文件头'); process.exit(2); }

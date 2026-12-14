// 回归序列脚本（#105）：播放调度、外壳两种对照用的指令序列——接口检查 1 条、随机序列按种子生成。
// 原来是 play-reference.js / shell-reference.js 的 script 子命令；那两个参考端要 JS 参考引擎和宿主页才能「跑」，已退役，
// 但「生成序列」不依赖引擎，原样搬到这里（种子 1..3 和接口检查的输出和 golden/ 里存着的逐字节一样），
// regress.sh 用它补新的随机序列。
// 用法：node sequence.js <播放|外壳> <输出.json> <接口检查|随机> [种子=1]
'use strict';
const fs = require('fs');
const STEP = 1000 / 60;
function lcg(seed) { let s = seed >>> 0; return () => { s = (Math.imul(s, 1664525) + 1013904223) >>> 0; return s / 4294967296; }; }

// ---------------- 播放调度（play_check 跑；原 play-reference.js）----------------
const 播放 = (() => {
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
  return {scriptCheck, scriptRandom};
})();

// ---------------- 外壳（shell_check 跑；原 shell-reference.js）----------------
const 外壳 = (() => {
  const SCALE = 2;   // 页面缩放（同 shell-reference.js：就绪时 setScale 2）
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
  return {scriptCheck, scriptRandom};
})();

const [kind, out, which, seed] = process.argv.slice(2);
const g = {播放, 外壳}[kind];
if (!g || !out || !['接口检查', '随机'].includes(which)) { console.error('用法：node sequence.js <播放|外壳> <输出.json> <接口检查|随机> [种子=1]'); process.exit(2); }
const s = which === '随机' ? g.scriptRandom(+(seed || 1)) : g.scriptCheck();
fs.writeFileSync(out, JSON.stringify(s, null, 1));
console.log('脚本', kind, s.kind, s.seed ?? '', '指令', s.ops.length, '时长', s.end);

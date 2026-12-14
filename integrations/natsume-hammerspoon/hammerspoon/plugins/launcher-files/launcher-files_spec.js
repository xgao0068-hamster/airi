// 启动器 · 搜文件的网页那一块（part.js，接在真的 launcher.js 后面跑）（#235）：
// 打字以后等多久才让 Lua 起 mdfind、什么时候让它掐掉、哪份结果算数。
// 假 DOM 照 launcher-browser_spec.js；setTimeout 排进队列、performance.now 是假时钟，advance(毫秒) 让到点的跑。
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const T = require('../../test/framework.js');
const { it, eq, ok } = T;

function boot() {
  const handlers = {};
  const sent = [];
  const noop = () => {};
  let clock = 1000, timerSeq = 0;
  const timers = new Map();   // id → { at, fn }
  // 假的 Lua 那头（launcher.lua 的 fromPage）：收起以后、或者带着旧呼出代号（gen）发来的消息丢掉；
  // 页面发来 hide（空框再按 Esc）时照 M.hide 的顺序：先记成收起，再调网页的 close
  let visible = true, gen = 0;
  function element() {
    const children = new Map();
    let first = null;
    return {
      value: '', style: {}, dataset: {}, classList: { add: noop, remove: noop, toggle: noop, contains: () => false },
      focus: noop, select: noop, dispatchEvent: noop, offsetHeight: 0, offsetWidth: 0,
      get firstChild() { return first || (first = element()); },
      addEventListener(name, fn) { this[name] = fn; },
      querySelector(name) {
        if (name === '.pv') return null;
        if (!children.has(name)) children.set(name, element());
        return children.get(name);
      },
      querySelectorAll: () => [],
    };
  }
  const doc = element();
  const context = vm.createContext({
    performance: { now: () => clock }, Date, Math, JSON, Set, Map, Event: function () {},
    document: {
      readyState: 'loading', documentElement: doc, getElementById: (id) => doc.querySelector(id),
      querySelector: (name) => doc.querySelector(name), addEventListener: (name, fn) => { handlers[name] = fn; },
    },
    window: { webkit: { messageHandlers: { launcher: { postMessage: (msg) => {
      const got = visible && (msg.gen === undefined || msg.gen === gen);
      sent.push(Object.assign({ at: clock, got }, msg));
      if (got && msg.type === 'hide') timers.set(++timerSeq, { at: clock, fn: () => hide() });
    } } } } },
    setInterval: () => 0, clearInterval: noop, requestAnimationFrame: noop,
    setTimeout: (fn, ms) => { const id = ++timerSeq; timers.set(id, { at: clock + (ms || 0), fn }); return id; },
    clearTimeout: (id) => { timers.delete(id); },
  });
  for (const src of ['../launcher/launcher.js', 'part.js']) {
    vm.runInContext(fs.readFileSync(path.join(__dirname, src), 'utf8'), context, { filename: src });
  }
  handlers.DOMContentLoaded();
  const { launcher, launcherCore } = context.window;
  // 列表里推了哪些行（核心不对外给 items，这里在 push 上接一下）
  let pushed = [];
  const push0 = launcherCore.push;
  launcherCore.push = (row) => { pushed.push(row); return push0(row); };
  const input = doc.querySelector('q');
  function advance(ms) {
    const end = clock + ms;
    for (;;) {
      let next = null;
      for (const [id, t] of timers) if (t.at <= end && (!next || t.at < next[1].at)) next = [id, t];
      if (!next) break;
      timers.delete(next[0]);
      clock = Math.max(clock, next[1].at);
      next[1].fn();
    }
    clock = end;
  }
  // 打一个字：框里的字换成 q，触发 input；gap 是离上一个字多久（先让时钟走过去）
  const type = (q, gap = 0) => { advance(gap); input.value = q; input.input(); };
  const key = (k, o = {}) => handlers.keydown(Object.assign({ key: k, metaKey: false, preventDefault: noop }, o));
  const asks = () => sent.filter((m) => m.type === 'files' && m.q);
  const cancels = () => sent.filter((m) => m.type === 'files' && m.cancel);
  const rows = () => { pushed = []; launcherCore.update('keep'); return pushed; };
  // 收起（热键、点了别处、空框 Esc）：Lua 先记成收起，再让网页留着这次的字；呼出：新的呼出代号，30 秒内放回这一屏
  function hide(keep = true) { if (!visible) return; visible = false; launcher.close({ keep }); }
  function show() { visible = true; gen++; launcher.open({ usage: {}, gen }); }
  const got = () => asks().filter((m) => m.got);          // Lua 真收到的问
  // Lua 回结果：答最后收到的那次问（同 init.lua：结果带着问的序号、查的什么）
  const answer = (list) => { const a = got().at(-1); launcher.setFiles({ seq: a.seq, q: a.q, list }); return a; };
  const shownFiles = () => rows().filter((x) => x.kind === 'file').map((x) => x.file.path);
  return { launcher, launcherCore, type, key, sent, asks, cancels, advance, rows, now: () => clock, hide, show, got, answer, shownFiles };
}

// 进文件屏：f 空格（之后停一会儿，免得算成连打）
function intoFiles(P) {
  P.launcher.open({ usage: {} });
  P.type('f ');
  eq(P.launcherCore.mode(), 'files');
  P.advance(1000);
}

T.section('#235 停手多久才问 Lua');

it('停了一会儿再打第二个字（够两个字了）：40 ms 内就让 Lua 起 mdfind（原来固定 120 ms）', () => {
  const P = boot();
  intoFiles(P);
  P.type('a');
  P.type('ab', 600);
  P.advance(40);
  eq(P.asks().length, 1, '40 ms 内问了');
  eq(P.asks()[0].q, 'ab');
});

it('连着打（每字隔 70 ms）：中间的都不问，停手以后只问最后那一次', () => {
  const P = boot();
  intoFiles(P);
  P.type('a');
  for (const q of ['ab', 'abc', 'abcd', 'abcde', 'abcdef', 'abcdefg']) P.type(q, 70);
  P.advance(500);
  eq(P.asks().length, 1, '只问一次');
  eq(P.asks()[0].q, 'abcdefg');
});

it('停手以后最多等 120 ms 就问（不管之前打得多快多慢）', () => {
  for (const gap of [40, 70, 100, 115, 150, 300, 800]) {
    const P = boot();
    intoFiles(P);
    P.type('a');
    P.type('ab', gap);
    P.type('abc', gap);
    const t0 = P.now();
    P.advance(1000);
    const last = P.asks().at(-1);
    ok(last && last.q === 'abc', '问了 abc（隔 ' + gap + ' ms）');
    ok(last.at - t0 <= 120, '隔 ' + gap + ' ms 打字时停手后等了 ' + (last.at - t0) + ' ms');
  }
});

it('问 Lua 时带上等了多久（日志用）', () => {
  const P = boot();
  intoFiles(P);
  P.type('a');
  P.type('ab', 600);
  P.advance(200);
  const a = P.asks()[0];
  eq(typeof a.wait, 'number');
  ok(a.wait >= 0 && a.wait <= 120);
});

T.section('#235 新输入、退出：在跑的 mdfind 掐掉，迟到的结果作废');

it('问了以后又打字：马上告诉 Lua 掐掉在跑的那个', () => {
  const P = boot();
  intoFiles(P);
  P.type('a');
  P.type('ab', 600);
  P.advance(200);
  P.type('abx', 50);
  eq(P.cancels().length, 1, '打字当场告诉 Lua 不要了');
  eq(P.cancels()[0].seq, P.asks()[0].seq);
});

it('问了以后又打字（新的还没发出去）：旧那次的结果晚到不显示', () => {
  const P = boot();
  intoFiles(P);
  P.type('a');
  P.type('ab', 600);
  P.advance(200);
  const seq = P.asks()[0].seq;
  P.type('abx', 50);
  P.launcher.setFiles({ seq, q: 'ab', list: [{ path: '/Users/x/abx-old.txt', dir: false, t: 1 }] });
  const r = P.rows();
  ok(!r.some((x) => x.kind === 'file'), '旧那次的结果不显示');
});

it('Esc 退出文件屏：在跑的那个掐掉', () => {
  const P = boot();
  intoFiles(P);
  P.type('a');
  P.type('ab', 600);
  P.advance(200);
  P.key('Escape');
  eq(P.launcherCore.mode(), null);
  eq(P.cancels().length, 1);
});

it('删到不够两个字：在跑的那个掐掉，也不再问', () => {
  const P = boot();
  intoFiles(P);
  P.type('a');
  P.type('ab', 600);
  P.advance(200);
  P.type('a', 300);
  P.advance(500);
  eq(P.cancels().length, 1);
  eq(P.asks().length, 1);
});

it('没有在跑的（结果已经回来了）：打字不发多余的「不要了」', () => {
  const P = boot();
  intoFiles(P);
  P.type('a');
  P.type('ab', 600);
  P.advance(200);
  const a = P.asks()[0];
  P.launcher.setFiles({ seq: a.seq, q: 'ab', list: [] });
  P.type('abc', 500);
  eq(P.cancels().length, 0);
});

it('还在找时收起（Esc），30 秒内再呼出放回这一屏：收起时到的结果照样显示', () => {
  const P = boot();
  intoFiles(P);
  P.type('a');
  P.type('re', 600);
  P.advance(200);
  const a = P.asks()[0];
  P.launcher.close({ keep: true });
  P.launcher.setFiles({ seq: a.seq, q: 're', list: [{ path: '/Users/x/report.pdf', dir: false, t: 1 }] });
  P.advance(1000);
  P.launcher.open({ usage: {} });
  eq(P.launcherCore.mode(), 'files');
  eq(P.launcherCore.query(), 're');
  const got = P.rows().filter((x) => x.kind === 'file').map((x) => x.file.path);
  eq(JSON.stringify(got), JSON.stringify(['/Users/x/report.pdf']));
});

it('还在找时收起，再呼出放回这一屏以后结果才到：照样显示', () => {
  const P = boot();
  intoFiles(P);
  P.type('a');
  P.type('re', 600);
  P.advance(200);
  const a = P.asks()[0];
  P.launcher.close({ keep: true });
  P.advance(1000);
  P.launcher.open({ usage: {} });
  P.launcher.setFiles({ seq: a.seq, q: 're', list: [{ path: '/Users/x/report.pdf', dir: false, t: 1 }] });
  const got = P.rows().filter((x) => x.kind === 'file').map((x) => x.file.path);
  eq(JSON.stringify(got), JSON.stringify(['/Users/x/report.pdf']));
});

T.section('#235 收起再呼出（走假 Lua 的收起过滤）：放回这一屏时要有结果，不卡在「在找…」');

const REPORT = [{ path: '/Users/x/report.pdf', dir: false, t: 1 }];

it('防抖还没到点就收起：收起时不发问；30 秒内再呼出放回这一屏，当场问一次，结果出来', () => {
  const P = boot();
  intoFiles(P);
  P.type('a');
  P.type('re', 600);          // 停过一会儿：30 ms 后才问
  P.advance(10);
  P.hide();                   // 热键收起
  P.advance(1000);
  eq(P.asks().filter((m) => !m.got).length, 0, '收着时不发（Lua 会丢掉）');
  P.show();
  eq(P.launcherCore.mode(), 'files');
  eq(P.launcherCore.query(), 're');
  P.advance(50);
  eq(P.got().length, 1, '再呼出后问了一次');
  eq(P.got()[0].q, 're');
  P.answer(REPORT);
  eq(JSON.stringify(P.shownFiles()), JSON.stringify(['/Users/x/report.pdf']));
});

it('防抖没到点就收起、再呼出：只补一个空格（查的一样）也照样有结果，不被「在问着」挡住', () => {
  const P = boot();
  intoFiles(P);
  P.type('a');
  P.type('re', 600);
  P.advance(10);
  P.hide();
  P.advance(1000);
  P.show();
  P.type('re ', 400);
  P.advance(500);
  ok(P.got().length >= 1, '问了');
  P.answer(REPORT);
  eq(JSON.stringify(P.shownFiles()), JSON.stringify(['/Users/x/report.pdf']));
});

it('Esc 先退出文件屏、再按 Esc 收起：30 秒内再呼出放回这几个字，重新问一次，结果出来', () => {
  const P = boot();
  intoFiles(P);
  P.type('a');
  P.type('re', 600);
  P.advance(200);
  const first = P.got()[0];
  ok(first, '收起前问过一次');
  P.key('Escape');            // 退出文件屏：在跑的掐掉
  eq(P.launcherCore.mode(), null);
  P.key('Escape');            // 空框：收起（页面发 hide，Lua 收起）
  P.advance(10);
  P.advance(1000);
  P.show();
  eq(P.launcherCore.mode(), 'files');
  eq(P.launcherCore.query(), 're');
  P.advance(50);
  eq(P.got().length, 2, '再呼出后重新问了');
  ok(P.got()[1].seq !== first.seq, '新的序号');
  eq(P.got()[1].q, 're');
  P.answer(REPORT);
  eq(JSON.stringify(P.shownFiles()), JSON.stringify(['/Users/x/report.pdf']));
});

it('守护：收起时结果已经到了，再呼出直接显示，不重问', () => {
  const P = boot();
  intoFiles(P);
  P.type('a');
  P.type('re', 600);
  P.advance(200);
  P.hide();
  P.answer(REPORT);           // 收着时 Lua 照样送到
  P.advance(1000);
  P.show();
  P.advance(500);
  eq(P.asks().length, 1, '不重问');
  eq(JSON.stringify(P.shownFiles()), JSON.stringify(['/Users/x/report.pdf']));
});

it('守护：收起时已经回了「没找到」（空结果），再呼出不重问', () => {
  const P = boot();
  intoFiles(P);
  P.type('a');
  P.type('zz', 600);
  P.advance(200);
  P.hide();
  P.answer([]);
  P.advance(1000);
  P.show();
  P.advance(500);
  eq(P.asks().length, 1, '不重问');
  ok(P.rows().some((x) => x.kind === 'none' && /没有找到/.test(x.html)), '显示没有找到');
});

it('守护：收起时还在问（Lua 收到了、没回），再呼出不重问，结果晚到照样显示', () => {
  const P = boot();
  intoFiles(P);
  P.type('a');
  P.type('re', 600);
  P.advance(200);
  P.hide();
  P.advance(1000);
  P.show();
  P.advance(500);
  eq(P.asks().length, 1, '不重问');
  eq(P.cancels().length, 0, '不掐');
  P.answer(REPORT);
  eq(JSON.stringify(P.shownFiles()), JSON.stringify(['/Users/x/report.pdf']));
});

it('守护：做成了事收起（下次空白呼出、回到主搜索）：再呼出不为上次的文件屏去问', () => {
  const P = boot();
  intoFiles(P);
  P.type('a');
  P.type('re', 600);
  P.advance(10);
  P.hide(false);
  P.advance(1000);
  P.show();
  P.advance(500);
  eq(P.launcherCore.mode(), null);
  eq(P.asks().length, 0);
});

it('真实桥接送来的空结果是 {}（Lua 的空表）：显示「没有找到」，不出错', () => {
  const P = boot();
  intoFiles(P);
  P.type('a');
  P.type('zz', 600);
  P.advance(200);
  const a = P.asks()[0];
  P.launcher.setFiles({ seq: a.seq, q: 'zz', list: {} });
  ok(P.rows().some((x) => x.kind === 'none' && /没有找到/.test(x.html)), '显示没有找到');
});

T.section('守护：结果条数和排序不变');

it('当前这次的结果回来：按文件名打分排，同分时最近改过的在前，和原来一样', () => {
  const P = boot();
  intoFiles(P);
  P.type('a');
  P.type('re', 600);
  P.advance(200);
  const a = P.asks()[0];
  const now = Date.now() / 1000;
  const list = [
    { path: '/Users/x/old/notes-re.md', dir: false, t: now - 86400 * 30 },
    { path: '/Users/x/report.pdf', dir: false, t: now - 86400 * 30 },
    { path: '/Users/x/new/report.pdf', dir: false, t: now - 60 },
    { path: '/Users/x/Reading', dir: true, t: now - 86400 * 2 },
    { path: '/Users/x/xx/area.txt', dir: false, t: now - 86400 * 100 },
  ];
  P.launcher.setFiles({ seq: a.seq, q: 're', list });
  const got = P.rows().filter((x) => x.kind === 'file').map((x) => x.file.path);
  eq(JSON.stringify(got), JSON.stringify(['/Users/x/new/report.pdf', '/Users/x/Reading', '/Users/x/report.pdf',
    '/Users/x/old/notes-re.md', '/Users/x/xx/area.txt']));
});

it('又打了字、新的还没回来时：上一份结果按新字过滤着先显示（不清空）', () => {
  const P = boot();
  intoFiles(P);
  P.type('a');
  P.type('re', 600);
  P.advance(200);
  const a = P.asks()[0];
  P.launcher.setFiles({ seq: a.seq, q: 're', list: [{ path: '/Users/x/report.pdf', dir: false, t: 1 }, { path: '/Users/x/red.txt', dir: false, t: 1 }] });
  P.type('rep', 500);
  const got = P.rows().filter((x) => x.kind === 'file').map((x) => x.file.path);
  eq(JSON.stringify(got), JSON.stringify(['/Users/x/report.pdf']));
});

T.done();

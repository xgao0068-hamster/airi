// 启动器网页每秒走字的节拍（PRO-527，PRO-418 盘点的后续）：只在开着时走。
// 呼出时先刷一次再起 1 秒节拍，收起就停；收着的时候页面里没有每秒的回调，重开立即是新的时间。
// 假 DOM 照 launcher_select_spec.js；计时器和时钟自己拨（pass），不等真时间。
// 旧代码（页面一加载就起 setInterval、收着时回调里 return）上：「收着时没有节拍」「呼出先刷一次」「收起就停」几条会失败。
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const T = require('../../test/framework.js');
const { it, eq } = T;

function boot() {
  const handlers = {};
  const noop = () => {};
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
  // 假时钟：Date.now / new Date() 都读 now；计时器排在 timers 里，pass(毫秒) 让到点的按顺序跑
  let now = Date.UTC(2026, 11, 6, 1, 0, 0);
  class FakeDate extends Date {
    constructor(...a) { if (a.length) super(...a); else super(now); }
    static now() { return now; }
  }
  const timers = new Map();
  let seq = 0;
  const add = (fn, ms, every) => { timers.set(++seq, { fn, at: now + (ms || 0), ms: ms || 0, every }); return seq; };
  const stop = (id) => { timers.delete(id); };
  const doc = element();
  const context = vm.createContext({
    performance, Date: FakeDate, Math, JSON, Set, Map, Event: function () {},
    document: {
      readyState: 'loading', documentElement: doc, getElementById: (id) => doc.querySelector(id),
      querySelector: (name) => doc.querySelector(name), addEventListener: (name, fn) => { handlers[name] = fn; },
    },
    window: { webkit: { messageHandlers: { launcher: { postMessage: noop } } } },
    setInterval: (fn, ms) => add(fn, ms, true), clearInterval: stop,
    setTimeout: (fn, ms) => add(fn, ms, false), clearTimeout: stop, requestAnimationFrame: noop,
  });
  vm.runInContext(fs.readFileSync(path.join(__dirname, 'launcher.js'), 'utf8'), context, { filename: 'launcher.js' });
  handlers.DOMContentLoaded();
  const { launcher, launcherCore } = context.window;
  // 一行日程「还有 N 分钟」（data-ev 是开始、结束的秒数）：列表里画出来的就是这种节点
  const body = doc.querySelector('body');
  const ev = { dataset: {}, textContent: '' };
  body.querySelectorAll = (sel) => (sel === '[data-ev]' && ev.dataset.ev ? [ev] : []);
  // 插件的 tick（计时的「还剩」就挂在这上面）：记下每次被调的时刻
  const ticks = [];
  launcherCore.register({ name: 'beat-spec', tick: () => ticks.push(now) });
  return {
    launcher, ev, ticks,
    now: () => now,
    beats: () => [...timers.values()].filter((t) => t.every).length,   // 还挂着的每秒节拍
    pass(ms) {
      const until = now + ms;
      for (;;) {
        let id = 0, t = null;
        for (const [k, x] of timers) if (x.at <= until && (!t || x.at < t.at)) { id = k; t = x; }
        if (!t) break;
        now = t.at;
        if (t.every) t.at += t.ms; else timers.delete(id);
        t.fn();
      }
      now = until;
    },
  };
}

T.section('PRO-527 启动器的每秒走字只在开着时走');

it('还没呼出过：页面里没有每秒的节拍', () => {
  const P = boot();
  eq(P.beats(), 0, '页面一加载就起节拍是旧的做法');
  P.pass(5000);
  eq(P.ticks.length, 0);
});

it('呼出：先刷一次（不等一秒），之后每秒一次', () => {
  const P = boot();
  const t0 = P.now();
  P.launcher.open({ usage: {} });
  eq(JSON.stringify(P.ticks), JSON.stringify([t0]), '呼出当下就刷了一次');
  eq(P.beats(), 1);
  P.pass(3000);
  eq(JSON.stringify(P.ticks.map((t) => t - t0)), JSON.stringify([0, 1000, 2000, 3000]), '每秒一次，不多不少');
});

it('收起就停：收着的一分钟里一次回调都没有', () => {
  const P = boot();
  P.launcher.open({ usage: {} });
  P.pass(2000);
  const n = P.ticks.length;
  P.launcher.close({ keep: true });
  eq(P.beats(), 0, '收起时节拍要停掉，不是留着空转');
  P.pass(60000);
  eq(P.ticks.length, n, '收着时插件的 tick 不调');
});

it('重开：立即是新的时间，不用等下一秒', () => {
  const P = boot();
  P.ev.dataset.ev = (P.now() / 1000 + 40 * 60) + ',' + (P.now() / 1000 + 70 * 60);   // 40 分钟后开始的日程
  P.launcher.open({ usage: {} });
  eq(P.ev.textContent, '还有 40 分钟');
  P.launcher.close({ keep: true });
  P.pass(10 * 60 * 1000);
  eq(P.ev.textContent, '还有 40 分钟', '收着时不走');
  const n = P.ticks.length;
  P.launcher.open({ usage: {} });
  eq(P.ev.textContent, '还有 30 分钟', '重开当下就换成新的');
  eq(P.ticks.length, n + 1, '插件的 tick 也当下来一次');
});

it('已经开着又呼出（open 两次）：还是只有一个节拍，不会一秒走两下', () => {
  const P = boot();
  P.launcher.open({ usage: {} });
  P.launcher.open({ usage: {} });
  eq(P.beats(), 1);
  const n = P.ticks.length;
  P.pass(3000);
  eq(P.ticks.length - n, 3);
  P.launcher.close({});
  P.launcher.close({});
  eq(P.beats(), 0, '收两次也不出错');
});

T.done();

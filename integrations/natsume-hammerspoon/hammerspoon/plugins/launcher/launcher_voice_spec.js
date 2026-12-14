// 启动器语音命令模式（叫「夏目」进来的命令屏）：说「下一个」「第 N 个」选中以后说「执行」，执行的是说话前高亮的那一项（#191）。
// 念口令时实时转写先把「执」「执行」这些字放进输入框筛列表，口令认出来以后要回到说话前的字和选中；
// 说的话最后被认成搜索词时，照常按新词搜、回到第一行。
// 走真的 launcher.voice（Lua 的 M.voice 送来的同一套消息），发给 Lua 的消息收在 sent 里。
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
    performance, Date, Math, JSON, Set, Map, Event: function () {},
    document: {
      readyState: 'loading', documentElement: doc, getElementById: (id) => doc.querySelector(id),
      querySelector: (name) => doc.querySelector(name), addEventListener: (name, fn) => { handlers[name] = fn; },
    },
    window: { webkit: { messageHandlers: { launcher: { postMessage: (msg) => sent.push(msg) } } } },
    setInterval: noop, setTimeout: noop, clearTimeout: noop, requestAnimationFrame: noop,
  });
  for (const src of ['launcher.js', '../launcher-browser/part.js', '../launcher-player/part.js', '../launcher-procs/part.js']) {
    vm.runInContext(fs.readFileSync(path.join(__dirname, src), 'utf8'), context, { filename: src });
  }
  handlers.DOMContentLoaded();
  const { launcher, launcherCore } = context.window;
  const input = doc.querySelector('q');
  const type = (q) => { input.value = q; input.input(); };
  const key = (k, o = {}) => handlers.keydown(Object.assign({ key: k, metaKey: false, preventDefault: noop }, o));
  const v = (ev) => launcher.voice(ev);
  // 现在看到的列表：多少行、第一行和选中行的 key（用 where() 和 rows()，不碰页面内部）
  const view = () => ({ rows: launcherCore.rows(), sel: launcherCore.where().sel, q: input.value });
  // 实时转写的一段：送进去以后，输入框里确实是这段临时文字（定下的 + 没定的），列表确实按它筛过（行数或选中变了）。
  // 这样用例真的走了 liveSet 那条路：把 { text, pending } 消息屏蔽掉，这里就失败（验收 7221965155）
  function live(p, before) {
    const ev = typeof p === 'string' ? { text: p, pending: '' } : p;
    v(ev);
    const now = view();
    eq(now.q, (ev.text || '') + (ev.pending || ''), '临时文字放进了输入框');
    ok(now.rows !== before.rows || now.sel !== before.sel, '临时文字把列表筛过（行数或高亮变了）：' + JSON.stringify([before, now]));
  }
  // parts 里也可以放函数：说到一半时插一件事（后台刷新）
  const speak = (parts) => { const before = view(); for (const p of parts) if (typeof p === 'function') p(); else live(p, before); };
  // 说一句口令：实时转写一个字一个字出（liveSet），说完认成操作（voiceDo）
  const say = (parts, act, n) => { speak(parts); v({ act, n }); };
  // 说一句不是口令的话：实时转写出字，说完填进输入框（{ query }）
  const ask = (parts, q) => { speak(parts); v({ query: q }); };
  const runs = () => sent.filter((m) => m.type === 'voiceCmd');
  return { launcher, launcherCore, type, key, v, say, ask, sent, runs, input, view };
}

// 夏目的口令（Lua 送来的 cmds），排在命令屏「夏目」组最前面；20 个，第 14 个在第一屏外面
const CMDS = Array.from({ length: 20 }, (_, k) => ({ id: 'c' + (k + 1), name: 'Alpha ' + String(k + 1).padStart(2, '0') }));
function enter(P) {
  P.launcher.open({ usage: {}, gen: 7, voice: { word: '夏目', cmds: CMDS, query: '' } });
  P.v({ state: 'listen' });
  eq(P.launcherCore.mode(), 'cmds', '叫夏目进来是命令屏');
}
const 执行 = ['执', '执行'];
const 下一个 = ['下', '下一', '下一个'];

T.section('#191 说「执行」：执行说话前高亮的那一项');

it('第一屏：语音「下一个」选到第 2 项，再说「执行」，执行的是第 2 项', () => {
  const P = boot();
  enter(P);
  P.say(下一个, 'down');
  eq(P.launcherCore.where().sel, 1, '「下一个」选到第 2 项');
  const all = P.view().rows;
  P.v({ text: '执', pending: '' });
  eq(P.input.value, '执', '实时转写的字放进了输入框');
  ok(P.view().rows < all, '列表临时按「执」筛过');
  eq(P.launcherCore.where().sel, 0, '临时列表的高亮在第一行');
  P.v({ text: '执行', pending: '' });
  P.v({ act: 'enter' });
  eq(P.runs().length, 1);
  eq(P.runs()[0].id, 'c2');
  eq(P.input.value, '', '「执行」这几个字不留在输入框里');
});

it('滚出第一屏：选中第 14 项，说「执行」，执行的是第 14 项', () => {
  const P = boot();
  enter(P);
  for (let k = 0; k < 13; k++) P.key('ArrowDown');
  const before = P.launcherCore.where();
  eq(before.sel, 13);
  ok(before.top > 0, '已经滚下去了');
  P.v({ text: '执', pending: '' });
  eq(P.launcherCore.where().sel, 0, '临时列表的高亮在第一行');
  eq(P.launcherCore.where().top, 0, '临时列表回到顶上');
  P.v({ text: '执行', pending: '' });
  P.v({ act: 'enter' });
  eq(P.runs().length, 1);
  eq(P.runs()[0].id, 'c14');
});

it('连说三次「下一个」（每次都有实时转写）：一次往下走一行，「执行」是第 4 项', () => {
  const P = boot();
  enter(P);
  P.say(下一个, 'down');
  P.say(下一个, 'down');
  P.say(下一个, 'down');
  eq(P.launcherCore.where().sel, 3);
  P.say(执行, 'enter');
  eq(P.runs()[0].id, 'c4');
});

it('全程用语音：连说 13 次「下一个」滚出第一屏到第 14 项，再说「执行」，执行的是第 14 项', () => {
  const P = boot();
  enter(P);
  for (let k = 0; k < 13; k++) P.say(下一个, 'down');
  const w = P.launcherCore.where();
  eq(w.sel, 13);
  ok(w.top > 0, '已经滚下去了');
  P.say(执行, 'enter');
  eq(P.runs().length, 1);
  eq(P.runs()[0].id, 'c14');
});

it('「上一个」从说话前的那一项往上走', () => {
  const P = boot();
  enter(P);
  for (let k = 0; k < 5; k++) P.key('ArrowDown');
  P.say(['上', '上一', '上一个'], 'up');
  eq(P.launcherCore.where().sel, 4);
});

it('滚下去以后说「第二个」：是说话前这一屏看得见的第 2 行', () => {
  const P = boot();
  enter(P);
  for (let k = 0; k < 13; k++) P.key('ArrowDown');
  const { top } = P.launcherCore.where();
  ok(top > 0, '已经滚下去了');
  P.say(['第', '第二', '第二个'], 'pick', 2);
  eq(P.runs().length, 1);
  eq(P.runs()[0].id, 'c' + (top + 2));
});

it('实时转写中途出现临时文字再被纠正（灰字「只」「直行」→「执行」）：还是原来那一项', () => {
  const P = boot();
  enter(P);
  P.say(下一个, 'down');
  P.say([{ text: '', pending: '只' }, { text: '', pending: '直行' }, { text: '执', pending: '行' }, '执行'], 'enter');
  eq(P.runs()[0].id, 'c2');
});

it('实时转写出了字又全撤回（空的一句）：回到原来的字和选中，接着说「执行」照样是原项', () => {
  const P = boot();
  enter(P);
  for (let k = 0; k < 13; k++) P.key('ArrowDown');
  const before = P.launcherCore.where();
  P.v({ text: '', pending: '嗯' });
  eq(P.input.value, '嗯', '灰字放进了输入框');
  eq(P.launcherCore.where().sel, 0, '临时列表的高亮在第一行');
  P.v({ text: '', pending: '' });
  const w = P.launcherCore.where();
  eq(w.sel, before.sel, '撤回以后选中不变');
  eq(w.top, before.top, '屏上的位置不变');
  P.say(执行, 'enter');
  eq(P.runs()[0].id, 'c14');
});

// 命令屏的结果只来自命令表（Lua 的夏目口令 + COMMANDS）；setApps、setTabs 这类后台刷新不改它。
// 这里用插件注册一条排在最前面的命令再 update('keep')，模拟「说话当中命令屏的列表变了」：原项往下挪了一行
it('实时转写当中命令屏的列表变了（前面多了一行，再 update keep）：「执行」还是说话前那一项', () => {
  const P = boot();
  enter(P);
  P.say(下一个, 'down');
  const rows0 = P.view().rows;
  const grow = () => {
    P.launcherCore.register({ commands: [{ id: 'beta', name: 'Beta 新命令', group: '夏目', order: -500 }] });
    P.launcherCore.update('keep');
  };
  P.say(['执', grow, '执行'], 'enter');
  eq(P.runs().length, 1);
  eq(P.runs()[0].id, 'c2', '跟着原项走，不是挪到第 2 行的那一项');
  eq(P.view().rows, rows0 + 1, '列表确实多了一行');
  eq(P.launcherCore.where().sel, 2, '原项现在在第 3 行');
});

T.section('#191 被认成搜索词：照常按新词搜、回到第一行');

it('选中第 2 项后说了一句搜索词：按新词筛，选中第一行，「执行」是新列表的第一行', () => {
  // 新列表的第一行是哪一项：没选过东西、直接说这句搜索词再「执行」
  const B = boot();
  enter(B);
  B.ask(['alpha', 'alpha 1'], 'alpha 1');
  B.say(执行, 'enter');
  const firstRow = B.runs()[0].id;
  const P = boot();
  enter(P);
  P.say(下一个, 'down');
  P.ask(['alpha', 'alpha 1'], 'alpha 1');
  eq(P.input.value, 'alpha 1');
  eq(P.launcherCore.where().sel, 0, '回到第一行');
  P.say(执行, 'enter');
  eq(P.runs().length, 1);
  eq(P.runs()[0].id, firstRow);
  ok(firstRow !== 'c2', '不是搜索前选中的那一项');
});

it('搜索词之后再「下一个」「执行」：在新列表里从第一行往下走', () => {
  const P = boot();
  enter(P);
  for (let k = 0; k < 13; k++) P.key('ArrowDown');
  P.ask(['alpha', 'alpha 1'], 'alpha 1');
  P.say(下一个, 'down');
  eq(P.launcherCore.where().sel, 1);
  P.say(执行, 'enter');
  eq(P.input.value, 'alpha 1', '搜索词留着');
  eq(P.runs().length, 1);
  ok(P.runs()[0].id !== 'c14', '不是搜索前选中的那一项');
});

T.section('#165 语音执行也只执行一次');

it('说两次「执行」：只发一条', () => {
  const P = boot();
  enter(P);
  P.say(下一个, 'down');
  P.say(执行, 'enter');
  P.say(执行, 'enter');
  eq(P.runs().length, 1);
});

it('语音确认（不往输入框写字）：说「确定」执行的就是选中的那一项', () => {
  const P = boot();
  P.launcher.setApps([{ path: '/Applications/Notes.app', name: 'Notes' }, { path: '/Applications/Notepad.app', name: 'Notepad' }]);
  P.launcher.open({ usage: {} });
  P.type('note');
  P.key('ArrowDown');
  P.v({ confirm: { yes: '好', no: '不要', sure: '确定' }, state: 'listen' });
  P.v({ act: 'enter' });
  const opens = P.sent.filter((m) => m.type === 'open');
  eq(opens.length, 1);
  eq(opens[0].path, '/Applications/Notepad.app');
  eq(P.input.value, 'note');
});

T.done();

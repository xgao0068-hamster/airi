// 启动器 · 网页应用的网页那一块（part.js，接在真的 launcher.js 后面跑）：
// #201 停在标签页那屏时告诉 Lua 开始、停止重读标签页；后台换了一份标签页后选中项按 #164 留住，高亮和回车是同一项。
// 假 DOM 只够算行高和选中（和 plugins/launcher/launcher_select_spec.js 一样），发给 Lua 的消息收在 sent 里。
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const T = require('../../test/framework.js');
const { it, eq, ok } = T;

function boot() {
  const handlers = {};
  const sent = [];
  const ticks = new Map();  // launcher.js 开着时每秒一次的 setInterval（插件的 tick 挂在上面；收起时 clearInterval 掉）
  let tickSeq = 0;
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
    setInterval: (fn) => { ticks.set(++tickSeq, fn); return tickSeq; }, clearInterval: (id) => { ticks.delete(id); },
    setTimeout: noop, clearTimeout: noop, requestAnimationFrame: noop,
  });
  for (const src of ['../launcher/launcher.js', 'part.js']) {
    vm.runInContext(fs.readFileSync(path.join(__dirname, src), 'utf8'), context, { filename: src });
  }
  handlers.DOMContentLoaded();
  const { launcher, launcherCore } = context.window;
  const input = doc.querySelector('q');
  const type = (q) => { input.value = q; input.input(); };
  const key = (k, o = {}) => handlers.keydown(Object.assign({ key: k, metaKey: false, preventDefault: noop }, o));
  const modeMsgs = () => sent.filter((m) => m.type === 'tabsMode').map((m) => m.on);
  const lastTab = () => sent.filter((m) => m.type === 'tab').at(-1);
  const tick = () => [...ticks.values()].forEach((f) => f());
  return { launcher, launcherCore, type, key, sent, modeMsgs, lastTab, tick };
}

const A = { b: 'Safari', w: 5, i: 1, title: 'Alpha', url: 'https://a.example/' };
const B = { b: 'Safari', w: 5, i: 2, title: 'Bravo', url: 'https://b.example/' };
const C = { b: 'Safari', w: 5, i: 3, title: 'Charlie', url: 'https://c.example/' };
// 网页应用里关掉 B、新开 D 以后读到的：C 往前挪了一位
const C2 = Object.assign({}, C, { i: 2 });
const D = { b: 'Safari', w: 5, i: 3, title: 'Delta', url: 'https://d.example/' };

T.section('#201 停在标签页那屏才让 Lua 重读');

it('打 t 空格进标签页那屏：告诉 Lua 开始重读；Esc 退回主搜索：告诉它停', () => {
  const P = boot();
  P.launcher.open({ usage: {}, tabs: [A, B, C] });
  eq(P.modeMsgs().length, 0, '主搜索不重读');
  P.type('t ');
  eq(P.launcherCore.mode(), 'tabs');
  eq(JSON.stringify(P.modeMsgs()), '[true]');
  P.key('Escape');
  eq(P.launcherCore.mode(), null);
  eq(JSON.stringify(P.modeMsgs()), '[true,false]');
});

it('刚进前缀按 ⌫ 退回主搜索：也告诉 Lua 停', () => {
  const P = boot();
  P.launcher.open({ usage: {}, tabs: [A] });
  P.type('t ');
  P.key('Backspace');
  eq(P.launcherCore.mode(), null);
  eq(JSON.stringify(P.modeMsgs()), '[true,false]');
});

it('叫「夏目」直接换到命令那屏（不经退回主搜索）：下一份标签页到了时补一句停', () => {
  const P = boot();
  P.launcher.open({ usage: {}, tabs: [A] });
  P.type('t ');
  P.launcher.voice({ enter: true, cmds: [], word: '夏目' });
  eq(P.launcherCore.mode(), 'cmds');
  P.launcher.setTabs([A, B]);
  eq(JSON.stringify(P.modeMsgs()), '[true,false]');
  P.launcher.setTabs([A]);
  eq(JSON.stringify(P.modeMsgs()), '[true,false]', '只补一次');
});

it('叫「夏目」换屏后标签页一直没变（Lua 不重送 setTabs）：下一秒也补一句停', () => {
  const P = boot();
  P.launcher.open({ usage: {}, tabs: [A] });
  P.type('t ');
  P.tick();
  eq(JSON.stringify(P.modeMsgs()), '[true]', '还在标签页那屏，不说停');
  P.launcher.voice({ enter: true, cmds: [], word: '夏目' });
  P.tick();
  eq(JSON.stringify(P.modeMsgs()), '[true,false]');
  P.tick();
  eq(JSON.stringify(P.modeMsgs()), '[true,false]', '只补一次');
});

it('收起时还在标签页那屏、30 秒内再呼出放回去：重新告诉 Lua 开始', () => {
  const P = boot();
  P.launcher.open({ usage: {}, tabs: [A] });
  P.type('t ');
  P.launcher.close({ keep: true });
  P.launcher.open({ usage: {}, tabs: [A] });
  eq(P.launcherCore.mode(), 'tabs');
  eq(JSON.stringify(P.modeMsgs()), '[true,true]');
});

T.section('#201 后台换了一份标签页：选中项按 #164 留住，高亮和回车是同一项');

it('选中的 C 还在（前面关了 B、位置变了）：留在 C，回车切的是新位置的 C，带着网址', () => {
  const P = boot();
  P.launcher.open({ usage: {}, tabs: [A, B, C] });
  P.type('t ');
  P.key('ArrowDown'); P.key('ArrowDown');
  eq(P.launcherCore.where().sel, 2);
  P.launcher.setTabs([A, C2, D]);
  eq(P.launcherCore.where().sel, 1, '高亮跟着 C 挪到第 2 行');
  P.key('Enter');
  const t = P.lastTab();
  eq(t.i, 2, '回车用的是新位置');
  eq(t.url, 'https://c.example/', '带上网页里看到的网址，Lua 按它核对（不按旧列表查）');
});

it('选中的 B 被关了：回到第一行，回车切的是第一行', () => {
  const P = boot();
  P.launcher.open({ usage: {}, tabs: [A, B, C] });
  P.type('t ');
  P.key('ArrowDown');
  P.launcher.setTabs([A, C2, D]);
  eq(P.launcherCore.where().sel, 0);
  P.key('Enter');
  eq(P.lastTab().url, 'https://a.example/');
  eq(P.lastTab().i, 1);
});

it('打了字在筛：新开的标签页对得上就并进来，选中的那项不动', () => {
  const P = boot();
  P.launcher.open({ usage: {}, tabs: [A, B, C] });
  P.type('t ');
  P.type('a');                   // Alpha、Bravo、Charlie 都带 a
  const before = P.launcherCore.rows();
  P.key('ArrowDown');
  const was = P.launcherCore.where().sel;
  P.launcher.setTabs([A, B, C, D]);
  ok(P.launcherCore.rows() === before + 1, 'Delta 也带 a，并进来');
  eq(P.launcherCore.where().sel, was);
});

T.done();

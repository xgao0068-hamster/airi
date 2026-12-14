// 启动器网页（launcher.js + 网页应用 part.js）里「回车到底打开哪一项」：完整同名排第一（#163）、后台刷新不丢选中（#164）、
// 一次呼出只执行一次（#165 页面这边）。用真的按键、点击处理函数，假 DOM 只够算行高和选中；发给 Lua 的消息收在 sent 里，不打开任何应用。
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
  for (const src of ['launcher.js', '../launcher-browser/part.js', '../launcher-player/part.js', '../launcher-procs/part.js', '../launcher-clipboard/part.js']) {
    vm.runInContext(fs.readFileSync(path.join(__dirname, src), 'utf8'), context, { filename: src });
  }
  handlers.DOMContentLoaded();
  const { launcher, launcherCore } = context.window;
  const input = doc.querySelector('q');
  const body = doc.querySelector('body');
  const type = (q) => { input.value = q; input.input(); };
  const key = (k, o = {}) => handlers.keydown(Object.assign({ key: k, metaKey: false, preventDefault: noop }, o));
  // 点第 n 个能选的行（和真页面一样经 $body 的 click）
  const click = (n) => body.click({ metaKey: false, target: { closest: () => ({ classList: { contains: () => false }, dataset: { i: String(n) } }) } });
  const opens = () => sent.filter((m) => m.type === 'open');
  const lastOpen = () => opens().at(-1);
  const wheel = (deltaY, timeStamp, deltaMode = 0) => body.wheel({ deltaY, timeStamp, deltaMode, preventDefault: noop });
  return { launcher, launcherCore, type, key, click, wheel, body, sent, opens, lastOpen };
}

const app = (name, file) => ({ path: '/Applications/' + (file || name) + '.app', name });
const now = () => Date.now() / 1000;

T.section('#163 完整同名排在更长的前缀前面，历史只在同一档里分先后');

it('输入 Safari：没历史的 Safari 排在有历史的 Safari Technology Preview 前面，回车、点第一行都打开 Safari', () => {
  const P = boot();
  P.launcher.setApps([app('Safari'), app('Safari Technology Preview')]);
  P.launcher.open({ usage: { '/Applications/Safari Technology Preview.app': { n: 10, t: now() } } });
  P.type('Safari');
  P.key('Enter');
  eq(P.lastOpen().path, '/Applications/Safari.app', '回车');
  P.launcher.open({ usage: { '/Applications/Safari Technology Preview.app': { n: 10, t: now() } } });
  P.type('Safari');
  P.click(0);
  eq(P.lastOpen().path, '/Applications/Safari.app', '鼠标点第一行');
});

it('大小写不同也算完整同名', () => {
  const P = boot();
  P.launcher.setApps([app('Safari Technology Preview'), app('Safari')]);
  P.launcher.open({ usage: { '/Applications/Safari Technology Preview.app': { n: 10, t: now() } } });
  P.type('SAFARI');
  P.key('Enter');
  eq(P.lastOpen().path, '/Applications/Safari.app');
});

it('只打了一部分前缀：两项同档，照旧按历史排', () => {
  const P = boot();
  P.launcher.setApps([app('Safari'), app('Safari Technology Preview')]);
  P.launcher.open({ usage: { '/Applications/Safari Technology Preview.app': { n: 10, t: now() } } });
  P.type('saf');
  P.key('Enter');
  eq(P.lastOpen().path, '/Applications/Safari Technology Preview.app');
});

it('两个同名的应用：都算完整同名，有历史的那个在前', () => {
  const P = boot();
  P.launcher.setApps([app('Safari'), { path: '/Users/x/Applications/Safari.app', name: 'Safari' }, app('Safari Technology Preview')]);
  P.launcher.open({ usage: { '/Users/x/Applications/Safari.app': { n: 3, t: now() }, '/Applications/Safari Technology Preview.app': { n: 10, t: now() } } });
  P.type('safari');
  P.key('Enter');
  eq(P.lastOpen().path, '/Users/x/Applications/Safari.app');
});

it('中英拼起来的名字（SampleChat 示例信使）：打英文名或中文名都算完整同名', () => {
  const P = boot();
  const usage = { '/Applications/SampleChatWork.app': { n: 10, t: now() } };
  // names 是 Lua（appEntry）拼名字之前的那几段
  P.launcher.setApps([{ path: '/Applications/SampleChatWork.app', name: 'SampleChat Work 企业示例信使', names: ['SampleChat Work', '企业示例信使'] },
    { path: '/Applications/SampleChat.app', name: 'SampleChat 示例信使', names: ['SampleChat', '示例信使'] }]);
  P.launcher.open({ usage });
  P.type('samplechat');
  P.key('Enter');
  eq(P.lastOpen().path, '/Applications/SampleChat.app', '英文名');
  P.launcher.open({ usage });
  P.type('示例信使');
  P.key('Enter');
  eq(P.lastOpen().path, '/Applications/SampleChat.app', '中文名');
});

it('缩写（散开）对上的照旧能选中', () => {
  const P = boot();
  P.launcher.setApps([app('Safari'), app('Safari Technology Preview')]);
  P.launcher.open({ usage: {} });
  P.type('stp');
  P.key('Enter');
  eq(P.lastOpen().path, '/Applications/Safari Technology Preview.app');
});

const many = () => Array.from({ length: 20 }, (_, k) => app('App ' + String(k + 1).padStart(2, '0')));

T.section('PRO-429 滚轮步进和剪贴板更新');

function scrollable() {
  const P = boot();
  P.launcher.setApps(many());
  P.launcher.open({ usage: {} });
  P.type('app');
  return P;
}

it('小幅滚动累积到 32 px 才走一行，保留余数，大幅滚动最多走三行', () => {
  const P = scrollable();
  const where = P.launcherCore.where;
  for (let i = 0; i < 7; i++) P.wheel(4, i);
  eq(where().top, 0);
  P.wheel(8, 7);
  eq(where().top, 1);
  eq(where().sel, 1, '原选中行滚出了视口，高亮夹到第一条可见行');
  P.wheel(28, 8);
  eq(where().top, 2, '上次剩下的 4 px 也算');
  P.wheel(320, 9);
  eq(where().top, 5);
  P.wheel(1, 10);
  eq(where().top, 5, '不把限速丢掉的行算到下次');
  P.wheel(-32, 11);
  eq(where().top, 4);
  eq(where().sel, 5, '原选中行还可见，高亮留在原行');
});

it('方向反转、超过 150 ms 和按行滚轮会清掉像素余数', () => {
  const P = scrollable();
  const top = () => P.launcherCore.where().top;
  P.wheel(100, 0, 1);
  eq(top(), 1, '按行事件无论大小只滚一行');
  P.wheel(31, 1);
  P.wheel(-4, 2);
  P.wheel(-28, 3);
  eq(top(), 0, '反向后从零开始累计');
  P.wheel(31, 4);
  P.wheel(1, 155);
  eq(top(), 0, '隔了 151 ms');
  P.wheel(31, 305);
  eq(top(), 1, '正好 150 ms 仍累计');
  P.wheel(31, 306);
  P.wheel(-9, 307, 1);
  eq(top(), 0);
  P.wheel(1, 308);
  eq(top(), 0, '切回像素模式从零开始');
});

it('剪贴板增删只重建剪贴板列表，主搜索期间的变化在切过去时可见', () => {
  const P = scrollable();   // 主搜索框里有字，列表已有结果
  const clip = (id) => ({ id, kind: 'text', text: id, t: now() });
  let rebuilds = 0;
  Object.defineProperty(P.body, 'innerHTML', { set() { rebuilds++; } });
  P.launcher.addClip(clip('保留'));
  P.launcher.addClip(clip('移除'));
  P.launcher.removeClip('移除');
  eq(rebuilds, 0);
  P.type('c ');
  eq(P.launcherCore.mode(), 'clip');
  eq(P.launcherCore.rows(), 1);
  P.key('Backspace', { metaKey: true });
  eq(P.sent.at(-1).id, '保留');
  P.launcher.addClip(clip('新增'));
  eq(P.launcherCore.rows(), 2);
  P.launcher.removeClip('保留');
  eq(P.launcherCore.rows(), 1);
  P.key('Backspace', { metaKey: true });
  eq(P.sent.at(-1).id, '新增');
});

T.section('#164 后台刷新结果时留在原来选中的那一项上');

it('选中第 14 项（滚出第一屏）后补进标签页：选中项不变、还看得见，回车打开第 14 项', () => {
  const P = boot();
  P.launcher.setApps(many());
  P.launcher.open({ usage: {} });
  P.type('app');
  for (let k = 0; k < 13; k++) P.key('ArrowDown');
  eq(P.launcherCore.where().sel, 13);
  P.launcher.setTabs([{ b: 'Chrome', w: 1, i: 1, title: 'app docs', url: 'https://example.com/app' }]);
  const w = P.launcherCore.where();
  eq(w.sel, 13, '选中的还是第 14 项');
  ok(w.sel >= w.top && w.sel - w.top < 9, '在看得见的范围里');
  P.key('Enter');
  eq(P.lastOpen().path, '/Applications/App 14.app');
});

it('选中第 14 项后宿主 setApps（应用列表更新）：照样留在原项', () => {
  const P = boot();
  P.launcher.setApps(many());
  P.launcher.open({ usage: {} });
  P.type('app');
  for (let k = 0; k < 13; k++) P.key('ArrowDown');
  P.launcher.setApps(many().concat([app('Zoom')]));
  const w = P.launcherCore.where();
  eq(w.sel, 13);
  ok(w.sel >= w.top && w.sel - w.top < 9, '在看得见的范围里');
  P.key('Enter');
  eq(P.lastOpen().path, '/Applications/App 14.app');
});

it('首屏：3 个对得上的选中第 2 个，setApps 补一个不相干的应用，回车还是第 2 个', () => {
  const P = boot();
  P.launcher.setApps([app('Notes'), app('Notepad'), app('Notebook Pro')]);
  P.launcher.open({ usage: {} });
  P.type('note');
  P.key('ArrowDown');
  P.launcher.setApps([app('Notes'), app('Notepad'), app('Notebook Pro'), app('Zoom')]);
  eq(P.launcherCore.where().sel, 1);
  P.key('Enter');
  eq(P.lastOpen().path, '/Applications/Notepad.app');
});

it('后台刷新在选中项前面插了一行：跟着原项走', () => {
  const P = boot();
  P.launcher.setApps([app('Notes'), app('Notepad'), app('Notebook Pro')]);
  P.launcher.open({ usage: {} });
  P.type('note');
  P.key('ArrowDown');
  P.launcher.setApps([app('Note'), app('Notes'), app('Notepad'), app('Notebook Pro')]);
  P.key('Enter');
  eq(P.lastOpen().path, '/Applications/Notepad.app');
});

it('两个同网址的标签页（key 一样）选中第 2 个，标签页刷新后还是第 2 个', () => {
  const P = boot();
  const tabs = [{ b: 'Chrome', w: 1, i: 1, title: 'Docs', url: 'https://d.example/' }, { b: 'Chrome', w: 1, i: 2, title: 'Docs', url: 'https://d.example/' }];
  P.launcher.open({ usage: {}, tabs });
  P.type('t ');
  eq(P.launcherCore.mode(), 'tabs');
  P.key('ArrowDown');
  P.launcher.setTabs(tabs.concat([{ b: 'Chrome', w: 1, i: 3, title: 'Mail', url: 'https://m.example/' }]));
  eq(P.launcherCore.where().sel, 1);
  P.key('Enter');
  const tab = P.sent.filter((m) => m.type === 'tab').at(-1);
  eq(tab.i, 2);
});

it('原项没了：回到第一行，高亮和回车是同一项', () => {
  const P = boot();
  P.launcher.setApps(many());
  P.launcher.open({ usage: {} });
  P.type('app');
  for (let k = 0; k < 13; k++) P.key('ArrowDown');
  P.launcher.setApps(many().filter((a) => a.name !== 'App 14'));
  const w = P.launcherCore.where();
  eq(w.sel, 0); eq(w.top, 0);
  P.key('Enter');
  eq(P.lastOpen().path, '/Applications/App 01.app');
});

it('改了搜索词：照旧从第一行开始', () => {
  const P = boot();
  P.launcher.setApps(many());
  P.launcher.open({ usage: {} });
  P.type('app');
  for (let k = 0; k < 13; k++) P.key('ArrowDown');
  P.type('app 1');
  eq(P.launcherCore.where().sel, 0);
});

T.section('#165 一次呼出只执行一次（页面这边）');

it('连按两次回车：只发一条 open', () => {
  const P = boot();
  P.launcher.setApps([app('Safari')]);
  P.launcher.open({ usage: {}, gen: 3 });
  P.type('safari');
  P.key('Enter');
  P.key('Enter');
  eq(P.opens().length, 1);
  eq(P.lastOpen().gen, 3, '消息带着这次呼出的代号');
});

it('两次回车之间宿主已经收起：第二次不发', () => {
  const P = boot();
  P.launcher.setApps([app('Safari')]);
  P.launcher.open({ usage: {} });
  P.type('safari');
  P.key('Enter');
  P.launcher.close({});
  P.key('Enter');
  eq(P.opens().length, 1);
});

it('按住回车（键盘自动重复）：只算一下', () => {
  const P = boot();
  P.launcher.setApps([app('Safari')]);
  P.launcher.open({ usage: {} });
  P.type('safari');
  P.key('Enter', { repeat: true });
  eq(P.opens().length, 0, '自动重复的那几下不算按下');
  P.key('Enter');
  P.key('Enter', { repeat: true });
  eq(P.opens().length, 1);
});

it('点了一行再按回车：只发一条', () => {
  const P = boot();
  P.launcher.setApps([app('Safari')]);
  P.launcher.open({ usage: {} });
  P.type('safari');
  P.click(0);
  P.key('Enter');
  eq(P.opens().length, 1);
});

it('重新呼出以后能正常再执行一次', () => {
  const P = boot();
  P.launcher.setApps([app('Safari')]);
  P.launcher.open({ usage: {}, gen: 1 });
  P.type('safari');
  P.key('Enter');
  P.launcher.close({});
  P.launcher.open({ usage: {}, gen: 2 });
  P.type('safari');
  P.key('Enter');
  eq(P.opens().length, 2);
  eq(P.lastOpen().gen, 2);
});

it('没执行东西的回车（进命令屏）不算用掉这次呼出', () => {
  const P = boot();
  P.launcher.setApps([app('Safari')]);
  P.launcher.open({ usage: {} });
  P.type('日程');
  P.key('Enter');                  // 进「日程」那屏，不收起
  eq(P.launcherCore.mode(), 'events');
  P.key('Escape');
  P.type('safari');
  P.key('Enter');
  eq(P.opens().length, 1);
});

T.section('#165 按住回车：不收起的命令照旧连着做，收起的只算一下（验收预核对 7202544729）');

const held = (P, n) => { P.key('Enter'); for (let k = 0; k < n; k++) P.key('Enter', { repeat: true }); };

it('播放器那屏按住「大声一点」：每次自动重复都调一次', () => {
  const P = boot();
  P.launcher.open({ usage: {} });
  P.type('m ');
  eq(P.launcherCore.mode(), 'player');
  P.type('大声');
  held(P, 3);
  const louder = P.sent.filter((m) => m.type === 'player' && m.cmd === 'louder');
  eq(louder.length, 4);
  ok(louder.every((m) => m.keep), '都是不收起的');
});

it('播放器那屏后台刷新（setPlayer）以后接着按住，还是同一行', () => {
  const P = boot();
  P.launcher.open({ usage: {} });
  P.type('m ');
  P.type('小声');
  P.key('Enter');
  P.launcher.setPlayer({ target: 'x', name: '示例播放器', playing: true, vol: 40 });
  P.key('Enter', { repeat: true });
  eq(P.sent.filter((m) => m.type === 'player' && m.cmd === 'quieter').length, 2);
});

it('打开应用按住回车：只开一次', () => {
  const P = boot();
  P.launcher.setApps([app('Safari')]);
  P.launcher.open({ usage: {} });
  P.type('safari');
  held(P, 5);
  eq(P.opens().length, 1);
});

it('切标签页（插件的、做完就收起）按住回车：只发一次', () => {
  const P = boot();
  P.launcher.open({ usage: {}, tabs: [{ b: 'Chrome', w: 1, i: 1, id: 9, title: 'Docs', url: 'https://d.example/' }] });
  P.type('t ');
  held(P, 1);
  P.launcher.close({});            // Lua 收到 tab 就收起
  held(P, 3);
  eq(P.sent.filter((m) => m.type === 'tab').length, 1);
});

it('收不回的命令按住回车：只变成「再按一次」，不会替你按第二下', () => {
  const P = boot();
  P.launcher.open({ usage: {} });
  P.type('退出 hammerspoon');
  held(P, 5);
  eq(P.sent.filter((m) => m.type === 'hs').length, 0);
  P.key('Enter');                  // 松开再按一次才算
  eq(P.sent.filter((m) => m.type === 'hs').length, 1);
});

it('进别的屏的命令（日程）按住回车：进了那屏就停，不接着执行那屏的第一行', () => {
  const P = boot();
  P.launcher.open({ usage: {}, events: [{ id: 'e1', title: '组会', start: Date.now() / 1000 + 600, end: Date.now() / 1000 + 4200 }] });
  P.type('日程');
  held(P, 3);
  eq(P.launcherCore.mode(), 'events');
  eq(P.sent.filter((m) => m.type === 'openURL').length, 0);
});

it('收起期间撤销日历权限，再呼出时空表清掉旧会议', () => {
  const P = boot();
  P.launcher.open({ events: [{ title: '撤权前的会议', start: now() + 60, end: now() + 600 }] });
  P.type('日程'); P.key('Enter');
  ok(P.body.innerHTML.includes('撤权前的会议'));
  P.launcher.close({});
  P.launcher.open({ events: {} });  // hs.json 的空表
  P.type('日程'); P.key('Enter');
  ok(!P.body.innerHTML.includes('撤权前的会议'));
});

it('结束进程那屏连按、按住回车：同一个应用只退出一次', () => {
  const P = boot();
  P.launcher.open({ usage: {} });
  P.type('k ');
  P.launcher.setProcs([{ pid: 321, name: 'Mail', path: '/Applications/Mail.app', mem: 1e8, cpu: 1 }]);
  P.key('Enter');
  P.key('Enter');
  held(P, 3);
  const quits = P.sent.filter((m) => m.type === 'quit');
  eq(quits.length, 1);
  eq(quits[0].pid, 321);
});

it('结束进程：正常退出以后再 ⌥⌘↩ 强制结束照样能发；重新呼出也能再退一次', () => {
  const P = boot();
  P.launcher.open({ usage: {} });
  P.type('k ');
  P.launcher.setProcs([{ pid: 321, name: 'Mail', path: '/Applications/Mail.app', mem: 1e8, cpu: 1 }]);
  P.key('Enter');
  P.key('Enter', { metaKey: true, altKey: true });
  P.launcher.close({});
  P.launcher.open({ usage: {} });
  P.type('k ');
  P.launcher.setProcs([{ pid: 321, name: 'Mail', path: '/Applications/Mail.app', mem: 1e8, cpu: 1 }]);
  P.key('Enter');
  const quits = P.sent.filter((m) => m.type === 'quit');
  eq(quits.length, 3);
  eq(quits[1].force, true);
});

T.done();

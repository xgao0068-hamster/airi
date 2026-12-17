// 读标签页的 tabs.js（osascript -l JavaScript 跑的 JXA）：标题、网址、id 分几次读，中间关了一页时
// 不能把 B 的网址配上 C 的 id（#201 验收预核对：回车按 #167 的「id 优先」会切到 C）。
// 用假的 Application 跑 run()：每读一次网址之后可以让网页应用「关掉一页」。
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const T = require('../../test/framework.js');
const { it, eq, ok } = T;

const src = fs.readFileSync(path.join(__dirname, 'tabs.js'), 'utf8');

// tabs: [{ id, title, url }]；afterUrl(n, tabs)：第 n 次读完网址以后改 tabs（模拟用户这时关了、开了一页）
function browser(app, tabs, afterUrl) {
  let urlReads = 0;
  const win = {
    id: () => 77,
    tabs: {
      title: () => tabs.map((t) => t.title),
      name: () => tabs.map((t) => t.title),
      url: () => { const r = tabs.map((t) => t.url); urlReads++; if (afterUrl) afterUrl(urlReads, tabs); return r; },
      id: () => tabs.map((t) => t.id),
    },
  };
  return { app, win, reads: () => urlReads };
}
function run(browsers) {
  const ctx = vm.createContext({
    JSON,
    Application: (name) => {
      const b = browsers.find((x) => x.app === name);
      return { running: () => !!b, windows: () => (b ? [b.win] : []) };
    },
  });
  vm.runInContext(src, ctx, { filename: 'tabs.js' });
  return JSON.parse(vm.runInContext('run()', ctx));
}
const tab = (id, n) => ({ id, title: n.toUpperCase(), url: 'https://' + n + '.example/' });
const truth = { 'https://a.example/': 1, 'https://b.example/': 2, 'https://c.example/': 3, 'https://d.example/': 4 };
const closeB = (tabs) => { const k = tabs.findIndex((t) => t.id === 2); if (k >= 0) tabs.splice(k, 1); };

T.section('#201 标签页的网址和 id 要配对');

it('Chrome：读完网址、读 id 之前关了 B：不会把 B 的网址配上 C 的 id', () => {
  const out = run([browser('Google Chrome', [tab(1, 'a'), tab(2, 'b'), tab(3, 'c')], (n, tabs) => { if (n === 1) closeB(tabs); })]);
  for (const t of out) if (t.id !== undefined) eq(t.id, truth[t.url], t.url + ' 配的 id');
  ok(out.every((t) => t.id !== undefined), '重读一遍以后 id 都在');
  eq(out.map((t) => t.url).join(' '), 'https://a.example/ https://c.example/', '用的是关了以后的那一份');
});

it('Dia：读完网址后新开了一页 D（插在前面）：网址和 id 照样配得上', () => {
  const out = run([browser('Dia', [tab(1, 'a'), tab(3, 'c')], (n, tabs) => { if (n === 1) tabs.unshift(tab(4, 'd')); })]);
  for (const t of out) if (t.id !== undefined) eq(t.id, truth[t.url], t.url + ' 配的 id');
  eq(out.length, 3);
});

it('每次读都在变（一直在关、开）：三次都读不齐就不带 id（Chrome 退回按位置切、切前核对网址）', () => {
  let next = 10;
  const b = browser('Google Chrome', [tab(1, 'a'), tab(2, 'b'), tab(3, 'c')], (n, tabs) => { tabs.push({ id: next++, title: 'N', url: 'https://n' + next + '.example/' }); });
  const out = run([b]);
  ok(out.length > 0, '标签页还是列出来');
  ok(out.every((t) => t.id === undefined), '没有配错的 id');
  eq(b.reads(), 3, '最多读三次');
});

it('没人动：读一次就够，id 照常带上；Safari 没有 id、不多读', () => {
  const c = browser('Google Chrome', [tab(1, 'a'), tab(2, 'b')]);
  const s = browser('Safari', [{ title: 'S', url: 'https://s.example/' }]);
  const out = run([c, s]);
  eq(out.filter((t) => t.b === 'Chrome').map((t) => t.id).join(','), '1,2');
  eq(c.reads(), 1);
  eq(s.reads(), 1);
  eq(out.find((t) => t.b === 'Safari').id, undefined);
});

T.section('PRO-856 NatsumeAIRI 的报告模式');

function report(browsers, args) {
  const ctx = vm.createContext({
    JSON,
    Application: (name) => {
      const b = browsers.find((x) => x.app === name);
      return { running: () => !!b, windows: () => { if (b.refused) throw Object.assign(new Error('refused'), { errorNumber: -1743 }); return [b.win]; } };
    },
  });
  vm.runInContext(src, ctx, { filename: 'tabs.js' });
  ctx.args = args;
  return JSON.parse(vm.runInContext('run(args)', ctx));
}

it('只读点名的网页应用，没给权限的单独报出来', () => {
  const diaBrowser = browser('Dia', [tab(1, 'a')]);
  const safari = { app: 'Safari', refused: true };
  const chrome = browser('Google Chrome', [tab(2, 'b')]);
  const out = report([diaBrowser, safari, chrome], ['report', 'Dia', 'Safari']);
  eq(out.tabs.map((t) => t.b).join(','), 'Dia');
  eq(out.read.join(','), 'Dia');
  eq(out.denied.join(','), 'Safari');
  eq(chrome.reads(), 0, '没点名的不读');
});

it('没点名就全读', () => {
  const out = report([browser('Dia', [tab(1, 'a')]), browser('Google Chrome', [tab(2, 'b')])], ['report']);
  eq(out.read.join(','), 'Dia,Chrome');
});

T.section('PRO-911 -1743 和 -10004 分开，别的情况不冒充权限问题');

const fail = (code) => Object.assign(new Error('x'), { errorNumber: code });
// fails: { windows, id, title, url, ids } 里写错误码（或 Error）：那一步抛错
function flaky(app, tabs, fails) {
  const f = fails || {};
  const step = (k, val) => () => { if (f[k] !== undefined) throw (f[k] instanceof Error ? f[k] : fail(f[k])); return val(); };
  const win = {
    id: step('id', () => 5),
    tabs: {
      title: step('title', () => tabs.map((t) => t.title)),
      name: step('title', () => tabs.map((t) => t.title)),
      url: step('url', () => tabs.map((t) => t.url)),
      id: step('ids', () => tabs.map((t) => t.id)),
    },
  };
  return { app, win, windowsFail: f.windows };
}
function reportOf(browsers, args) {
  const ctx = vm.createContext({
    JSON,
    Application: (name) => {
      const b = browsers.find((x) => x.app === name);
      return { running: () => !!b, windows: () => { if (b.windowsFail !== undefined) throw (b.windowsFail instanceof Error ? b.windowsFail : fail(b.windowsFail)); return [b.win]; } };
    },
  });
  vm.runInContext(src, ctx, { filename: 'tabs.js' });
  ctx.args = args;
  return JSON.parse(vm.runInContext('run(args)', ctx));
}
const rep = (browsers) => reportOf(browsers, ['report']);

it('列窗口得 -10004：算 blocked，不是 denied，也不算 read', () => {
  const out = rep([flaky('Google Chrome', [tab(1, 'a')], { windows: -10004 })]);
  eq(out.blocked.join(','), 'Chrome');
  eq(out.denied.length, 0);
  eq(out.read.length, 0);
  eq(out.tabs.length, 0);
});

it('列窗口得 -1743：照旧算 denied，blocked 为空', () => {
  const out = rep([flaky('Safari', [], { windows: -1743 })]);
  eq(out.denied.join(','), 'Safari');
  eq(out.blocked.length, 0);
});

it('读标题、网址时得 -10004 或 -1743：也分别报出来，不当作读到了', () => {
  for (const [k, code, key] of [['url', -10004, 'blocked'], ['title', -10004, 'blocked'], ['id', -10004, 'blocked'], ['url', -1743, 'denied']]) {
    const out = rep([flaky('Google Chrome', [tab(1, 'a')], { [k]: code })]);
    eq(out[key].join(','), 'Chrome', k + ' ' + code);
    eq(out.read.length, 0, k + ' 不算读到');
    eq(out.tabs.length, 0);
  }
});

it('真实空列表：算读到了，两个权限列表都空', () => {
  const out = rep([flaky('Google Chrome', [])]);
  eq(out.read.join(','), 'Chrome');
  eq(out.denied.length + out.blocked.length, 0);
});

it('普通错误（别的错误码、没有错误码）：不冒充权限问题', () => {
  for (const f of [{ windows: -600 }, { windows: new Error('timeout') }, { url: -1728 }, { url: new Error('boom') }]) {
    const out = rep([flaky('Google Chrome', [tab(1, 'a')], f)]);
    eq(out.denied.length + out.blocked.length, 0, JSON.stringify(Object.keys(f)));
  }
});

it('列窗口抛别的错误（-600 或没有错误码）：read、denied、blocked 都不含它', () => {
  for (const code of [-600, new Error('quit')]) {
    const out = rep([flaky('Google Chrome', [tab(1, 'a')], { windows: code }), flaky('Dia', [tab(2, 'b')])]);
    eq(out.read.join(','), 'Dia');
    eq(out.denied.length + out.blocked.length, 0);
  }
});

it('可选的标签 id 读不到（含 -10004）：只是不带 id，标签照常列出，不算被挡', () => {
  const out = rep([flaky('Google Chrome', [tab(1, 'a'), tab(2, 'b')], { ids: -10004 })]);
  eq(out.read.join(','), 'Chrome');
  eq(out.blocked.length, 0);
  eq(out.tabs.length, 2);
  ok(out.tabs.every((t) => t.id === undefined));
});

it('多个网页应用部分成功：能读的照列，被挡的、拒绝的分别报', () => {
  const out = rep([
    flaky('Dia', [tab(1, 'a')]),
    flaky('Arc', [tab(2, 'b')], { windows: -10004 }),
    flaky('Safari', [], { windows: -1743 }),
    flaky('Google Chrome', [tab(3, 'c')]),
  ]);
  eq(out.read.join(','), 'Dia,Chrome');
  eq(out.blocked.join(','), 'Arc');
  eq(out.denied.join(','), 'Safari');
  eq(out.tabs.map((t) => t.b).join(','), 'Dia,Chrome');
});

it('不带参数：还是数组，被挡的不进数组', () => {
  const ctx = vm.createContext({ JSON, Application: (n) => ({ running: () => true, windows: () => { throw fail(-10004); } }) });
  vm.runInContext(src, ctx, { filename: 'tabs.js' });
  const out = JSON.parse(vm.runInContext('run()', ctx));
  ok(Array.isArray(out));
  eq(out.length, 0);
});

T.done();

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

T.done();

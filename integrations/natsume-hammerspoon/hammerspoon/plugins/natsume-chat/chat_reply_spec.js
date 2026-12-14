// 聊天卡上她的回复（#156 第二阶段）：plugins/natsume-chat/chat.html 的 render / speaking。
// 等首句只显示一次「夏目正在回复」；中文一句句显示，日语收着点「日」展开；有日语的句子能回听（▶），正在念的那句高亮、按钮变「■ 停」；
// 一句没回上时你那句标「没回上」，最下面「重发 / 改一改」；页头「朗读 开 / 关」；往上看历史时来了新回复不跳底，给「回到最新」（#132）。
// node 跑，不用网页应用：很小的假 DOM，log 的高度按内容长短算。
'use strict';
const fs = require('fs');
const path = require('path');
const vm = require('vm');
const T = require('../../test/framework.js');
const { it, eq, same, ok, has } = T;

const html = fs.readFileSync(path.join(__dirname, 'chat.html'), 'utf8');
const src = html.slice(html.lastIndexOf('<script>') + 8, html.lastIndexOf('</script>'));

function boot() {
  const els = {}, posted = [];
  const el = (id) => ({
    id, innerHTML: '', textContent: '', value: '', hidden: false, className: '', scrollTop: 0, clientHeight: 100,
    selectionStart: 0, selectionEnd: 0, on: {}, style: {}, dataset: {},
    get scrollHeight() { return id === 'log' ? Math.max(100, this.innerHTML.length) : 20; },
    setSelectionRange(a, b) { this.selectionStart = a; this.selectionEnd = b; },
    addEventListener(t, f) { (this.on[t] = this.on[t] || []).push(f); }, focus() {}, setPointerCapture() {},
    getBoundingClientRect() { return { height: 100 }; }, querySelectorAll() { return []; },
  });
  const document = { getElementById: (id) => els[id] || (els[id] = el(id)), addEventListener() {} };
  const sandbox = {
    window: { addEventListener() {} }, document, console, Date: { now: () => 1000 }, ResizeObserver: class { observe() {} },
    setInterval: () => 0, clearInterval() {}, setTimeout: () => 0, clearTimeout() {}, getComputedStyle: () => ({}), innerHeight: 600,
    webkit: { messageHandlers: { chat: { postMessage: (m) => posted.push(JSON.parse(JSON.stringify(m))) } } },
  };
  sandbox.globalThis = sandbox;
  vm.createContext(sandbox);
  vm.runInContext(fs.readFileSync(path.join(__dirname, 'md.js'), 'utf8'), sandbox, { filename: 'md.js' });
  vm.runInContext(src, sandbox, { filename: 'chat.html' });
  const $ = (id) => document.getElementById(id);
  const log = $('log');
  // 点卡片上的按钮：按 data-xxx 找（假的 closest：选择器里写的那个属性有就给）
  const click = (node, attrs) => (node.on.click || []).forEach((f) => f({
    preventDefault() {},
    target: { closest: (sel) => {
      const m = sel.match(/data-([a-z]+)/);
      return m && attrs[m[1]] !== undefined ? { dataset: attrs, disabled: false } : null;
    } },
  }));
  return { chat: sandbox.window.chat, $, log, posted, click, last: () => posted[posted.length - 1] };
}

const her = (id, zh, ja, extra = {}) => Object.assign({ who: 'her', id, zh, ja }, extra);
const you = (zh, extra = {}) => Object.assign({ who: 'you', zh, id: 'y-' + zh }, extra);

T.section('聊天卡 · 她的回复怎么显示');

it('等首句时只有一行「夏目正在回复」；首句出来就没有了', () => {
  const P = boot();
  P.chat.render({ title: '09:00', rows: [you('在吗')], wait: true });
  eq((P.log.innerHTML.match(/夏目正在回复/g) || []).length, 1);
  P.chat.render({ title: '09:00', rows: [you('在吗'), her('h1', '在呢', 'いるよ。')], wait: false });
  ok(!P.log.innerHTML.includes('夏目正在回复'));
});

it('日语收着，点「日」展开、再点收起；没日语的句子没有「日」和 ▶', () => {
  const P = boot();
  const st = { title: '09:00', rows: [you('早'), her('h1', '早上好。', 'おはよう。'), her('h2', '（没按格式的一句）', null)] };
  P.chat.render(st);
  has(P.log.innerHTML, '早上好。');
  ok(!P.log.innerHTML.includes('おはよう。'), '日语先收着');
  eq((P.log.innerHTML.match(/data-ja=/g) || []).length, 1, '只有有日语的那句有「日」');
  eq((P.log.innerHTML.match(/data-say=/g) || []).length, 1);
  P.click(P.log, { ja: 'h1' });
  has(P.log.innerHTML, 'おはよう。');
  P.click(P.log, { ja: 'h1' });
  ok(!P.log.innerHTML.includes('おはよう。'));
});

it('▶ 回听那句；正在念的那句高亮、按钮变「■ 停」，点了停；念完变回 ▶', () => {
  const P = boot();
  P.chat.render({ title: '09:00', rows: [her('h1', '一句', 'ひとつ。'), her('h2', '两句', 'ふたつ。')] });
  P.click(P.log, { say: 'h2' });
  same(P.last(), { type: 'replay', id: 'h2' });
  P.chat.speaking({ id: 'h2' });
  has(P.log.innerHTML, 'class="row now" data-id="h2"');
  has(P.log.innerHTML, 'data-stop="h2"');
  ok(!P.log.innerHTML.includes('data-say="h2"'));
  P.click(P.log, { stop: 'h2' });
  same(P.last(), { type: 'stopSpeak' });
  P.chat.speaking({ id: false });
  ok(!P.log.innerHTML.includes('row now'));
  has(P.log.innerHTML, 'data-say="h2"');
});

it('一句没回上：你那句标「没回上」，最下面「重发 / 改一改」；已经回了几句的中断没有这两个按钮', () => {
  const P = boot();
  P.chat.render({ title: '09:00', rows: [you('明天下雨吗', { state: 'fail' })], error: { title: '连不上 DeepSeek。', why: '看看网络或代理。', retry: true } });
  has(P.log.innerHTML, '没回上');
  has(P.log.innerHTML, 'data-retry');
  P.click(P.log, { retry: '1' });
  same(P.last(), { type: 'retry' });
  P.click(P.log, { edit: '1' });
  same(P.last(), { type: 'edit' });
  P.chat.render({ title: '09:00', rows: [you('讲个故事'), her('h1', '从前', 'むかし。')], error: { title: '连不上 DeepSeek。' } });
  ok(!P.log.innerHTML.includes('data-retry'));
  ok(!P.log.innerHTML.includes('没回上'));
});

it('页头「朗读 开」：点了告诉 Lua 关掉；关着时写「朗读 关」，点了打开', () => {
  const P = boot();
  P.chat.render({ title: '09:00', rows: [], read: true });
  has(P.$('hd').innerHTML, '朗读 开');
  P.click(P.$('hd'), { read: 'off' });
  same(P.last(), { type: 'readAloud', on: false });
  P.chat.render({ title: '09:00', rows: [], read: false });
  has(P.$('hd').innerHTML, '朗读 关');
  P.click(P.$('hd'), { read: 'on' });
  same(P.last(), { type: 'readAloud', on: true });
});

T.section('聊天卡 · 读历史不跳底（#132 回归）');

const many = (n, from = 0) => Array.from({ length: n }, (_, k) => { const i = k + from; return i % 2 ? her('h' + i, '她的第 ' + i + ' 句，长一点长一点', 'ながい。') : you('我的第 ' + i + ' 句'); });

it('在底部：新回复来了跟着往下', () => {
  const P = boot();
  P.chat.render({ title: '09:00', rows: many(20), scroll: true });
  P.chat.render({ title: '09:00', rows: many(22) });
  eq(P.log.scrollTop, P.log.scrollHeight);
  ok(P.$('jump').hidden);
});

it('往上看历史时：新回复、结束、出错都不动位置，出「回到最新」；点了回到底部', () => {
  const P = boot();
  P.chat.render({ title: '09:00', rows: many(20), scroll: true });
  P.log.scrollTop = 50;                              // 往上翻
  P.chat.render({ title: '09:00', rows: many(21), wait: true });
  eq(P.log.scrollTop, 50);
  ok(!P.$('jump').hidden, '有新内容：给入口');
  P.chat.render({ title: '09:00', rows: many(22) });
  P.chat.render({ title: '09:00', rows: many(22), error: { title: '连不上 DeepSeek。' } });
  eq(P.log.scrollTop, 50);
  (P.$('jumpBtn').on.click || []).forEach((f) => f({}));
  eq(P.log.scrollTop, P.log.scrollHeight);
  ok(P.$('jump').hidden);
});

it('往上看时她只回了一句、或者出错（顶替了「正在回复」那行）：也出「回到最新」（验收预核对 4）', () => {
  const P = boot();
  P.chat.render({ title: '09:00', rows: many(20), scroll: true });
  P.log.scrollTop = 50;
  P.chat.render({ title: '09:00', rows: many(20), wait: true });
  (P.$('jumpBtn').on.click || []).forEach((f) => f({}));
  P.log.scrollTop = 50;
  P.chat.render({ title: '09:00', rows: many(21) });   // 首句顶替「正在回复」
  ok(!P.$('jump').hidden, '只回一句也给入口');
  (P.$('jumpBtn').on.click || []).forEach((f) => f({}));
  P.chat.render({ title: '09:00', rows: many(21), wait: true });
  P.log.scrollTop = 50;
  P.chat.render({ title: '09:00', rows: many(21), error: { title: '连不上 DeepSeek。' } });   // 错误顶替
  ok(!P.$('jump').hidden, '出错也给入口');
});

it('记录满了（最前面那句被挤掉、行数不变）时来了首句：也出「回到最新」（Codex）', () => {
  const P = boot();
  P.chat.render({ title: '最近', rows: many(80), scroll: true });
  P.log.scrollTop = 50;
  P.chat.render({ title: '最近', rows: many(80), wait: true });
  (P.$('jumpBtn').on.click || []).forEach((f) => f({}));
  P.log.scrollTop = 50;
  P.chat.render({ title: '最近', rows: many(80, 1) });   // 挤掉一句、来了一句
  ok(!P.$('jump').hidden);
});

it('换正在念的那句、展开日语（重画）：不跳底，也不出「回到最新」', () => {
  const P = boot();
  P.chat.render({ title: '09:00', rows: many(20), scroll: true });
  P.log.scrollTop = 30;
  P.chat.speaking({ id: 'h19' });
  eq(P.log.scrollTop, 30, '上次 render 带的「拉到底」不再用');
  P.click(P.log, { ja: 'h19' });
  eq(P.log.scrollTop, 30);
  ok(P.$('jump').hidden);
});

it('你发出去（Lua 带 scroll）时拉到底', () => {
  const P = boot();
  P.chat.render({ title: '09:00', rows: many(20), scroll: true });
  P.log.scrollTop = 10;
  P.chat.render({ title: '09:00', rows: many(21), scroll: true });
  eq(P.log.scrollTop, P.log.scrollHeight);
});

T.section('聊天卡 · 接着聊（#180 PR-15）');

const MORE = { id: 'h2', items: [{ k: 'example', label: '举个例子' }, { k: 'simpler', label: '讲简单点' }] };

it('Lua 给了 more：那句下面一行「举个例子」「讲简单点」；没给就没有', () => {
  const P = boot();
  const rows = [you('闭包是什么'), her('h1', '闭包就是函数记住了周围的变量。', 'クロージャはね。'), her('h2', '之后在别处调用也还能用到。', 'あとでも使える。')];
  P.chat.render({ title: '09:00', rows });
  ok(!P.log.innerHTML.includes('data-more'), '没给 more 时没有按钮');
  P.chat.render({ title: '09:00', rows, more: MORE });
  eq((P.log.innerHTML.match(/data-more=/g) || []).length, 2, '两个按钮');
  has(P.log.innerHTML, '举个例子');
  has(P.log.innerHTML, '讲简单点');
  ok(P.log.innerHTML.indexOf('data-id="h2"') < P.log.innerHTML.indexOf('data-more'), '画在给的那句下面');
  ok(P.log.innerHTML.indexOf('data-id="h1"') < P.log.innerHTML.indexOf('data-id="h2"'));
  eq((P.log.innerHTML.match(/data-mid="h2"/g) || []).length, 2, '按钮带着那句的 id');
});

it('点「举个例子」：只报给 Lua（哪句、哪个），不发、不自己往框里写；按钮马上收起，连点只报一次', () => {
  const P = boot();
  const rows = [you('闭包是什么'), her('h2', '闭包就是函数记住了周围的变量。', 'クロージャはね。')];
  P.chat.render({ title: '09:00', rows, more: MORE });
  P.$('q').value = '我想问';
  const n0 = P.posted.length;
  const since = () => P.posted.slice(n0).filter((m) => m.type !== 'size');   // 按钮收起、卡片变矮时页面会报 size，不算
  P.click(P.log, { more: 'example', mid: 'h2' });
  same(since(), [{ type: 'more', id: 'h2', k: 'example' }], '只报一条 more，没有 send');
  eq(P.$('q').value, '我想问', '框里的字由 Lua 核过再经 insert 插，页面自己不动');
  ok(!P.log.innerHTML.includes('data-more'), '点过就收起');
  P.click(P.log, { more: 'simpler', mid: 'h2' });
  eq(since().length, 1, '连点（收起前排着的那下）不再报');
  P.chat.render({ title: '09:00', rows, more: MORE });
  ok(!P.log.innerHTML.includes('data-more'), 'Lua 那边的重画还没收到时也不再冒出来');
  P.chat.render({ title: '09:00', rows: rows.concat([you('嗯'), her('h4', '新的一段', 'あたらしい。')]), more: { id: 'h4', items: MORE.items } });
  eq((P.log.innerHTML.match(/data-mid="h4"/g) || []).length, 2, '新的一轮照样给');
});

T.done();

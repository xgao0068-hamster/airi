// PRO-431 启动器命中高亮：命中不在开头才标（词首、连着标出那一段，散开逐字标；开头、完整同名、别名、拼音不标），
// 以及长名字的命中落在省略号后面时把开头换成「…」（clipFrom 纯函数 + fitHits 量宽度，宽度由参数给，白盒用假的字宽表）。node 跑。
// 在旧代码上会失败的：「词首对上」「连着对上」「中文长标题」三条（旧的 marked 只标第 1 档），以及截头两节（旧代码没有）。
'use strict';
const T = require('../../test/framework.js');
const { it, eq, ok } = T;
const L = T.load('plugins/launcher/launcher.js', ['match', 'marked', 'clipFrom', 'fitHits', 'boldFont']);
const mark = (name, q) => L.marked(name, L.match(name, q));

T.section('命中高亮 marked');

it('开头对上（第 4 档）、完整同名（第 5 档）不标：字就在眼睛先看的地方', () => {
  eq(L.match('Hammerspoon', 'ham').tier, 4);
  eq(mark('Hammerspoon', 'ham'), 'Hammerspoon');
  eq(L.marked('Hammerspoon', { tier: 5, bonus: 0 }), 'Hammerspoon');
});

it('词首对上（第 3 档）：标出对上的那一段', () => {
  const m = L.match('Getting Started with Hammerspoon', 'ham');
  eq(m.tier, 3);
  eq(L.marked('Getting Started with Hammerspoon', m), 'Getting Started with <b>Ham</b>merspoon');
});

it('连着对上（第 2 档）：标出对上的那一段', () => {
  const m = L.match('Hammerspoon', 'spoon');
  eq(m.tier, 2);
  eq(L.marked('Hammerspoon', m), 'Hammer<b>spoon</b>');
});

it('中文长标题：命中在后面也标出来', () => {
  const t = '如何在 macOS 上用 Hammerspoon 给每个窗口配快捷键 - 知乎';
  eq(mark(t, '知乎'), '如何在 macOS 上用 Hammerspoon 给每个窗口配快捷键 - <b>知乎</b>');
  eq(mark(t, '窗口配'), '如何在 macOS 上用 Hammerspoon 给每个<b>窗口配</b>快捷键 - 知乎');
});

it('散开（第 1 档）照旧逐字标，挨着的字并成一段', () => {
  const m = L.match('Hammerspoon', 'hsp');
  eq(m.tier, 1);
  eq(L.marked('Hammerspoon', m), '<b>H</b>ammer<b>sp</b>oon');
});

it('别名、拼音对上的不标（显示的字里没有对应位置）', () => {
  eq(L.marked('示例信使', { tier: 2.5, bonus: 0 }), '示例信使');
  eq(L.marked('示例信使', { tier: 3, bonus: 0 }), '示例信使', '别名对上时 searchApps 只留 tier、bonus');
  eq(L.marked('示例信使', null), '示例信使');
});

it('命令屏拿「名字 + 别名」去比、只显示名字：命中在别名里或跨进别名的整行不标', () => {
  eq(L.marked('速查', L.match('速查 帮助 help', '帮助')), '速查');
  eq(L.marked('ab', L.match('ab cd', 'b c')), 'ab', '跨进别名');
  eq(L.marked('退出全部应用，留下前台的', L.match('退出全部应用，留下前台的 quit others', '前台')), '退出全部应用，留下<b>前台</b>的');
});

it('名字转小写后长度变了（İ）：不给位置，整行不标，免得标错字', () => {
  const m = L.match('İstanbul Guide', 'guide');
  ok(m && !m.pos, '对得上但没有 pos');
  eq(L.marked('İstanbul Guide', m), 'İstanbul Guide');
});

it('名字里的 < > & 照样转义', () => {
  eq(mark('<a> & b', 'b'), '&lt;a&gt; &amp; <b>b</b>');
});

T.section('长名字截头 clipFrom');

// 假的字宽表（px，16 号字）：汉字、全角 16，大写 W 15.1，「…」16，别的 8.8。emoji 是两个代理字，各 8.8
const px = (c) => (/[一-鿿，]/.test(c) ? 16 : c === 'W' ? 15.1 : c === '…' ? 16 : 8.8);
const len = (s) => { let x = 0; for (let i = 0; i < s.length; i++) x += px(s[i]); return x; };
const widthIn = (t) => (a, b) => len(t.slice(a, b));
const clip = (t, hits, budget) => L.clipFrom(t, hits, budget, widthIn(t), 16);
const ten = '一二三四五六七八九十';

it('命中本来就看得见：不截', () => {
  const t = ten.repeat(5) + '知乎';
  eq(clip(t, [2, 3], 480), 0);
  eq(clip('短标题 - 知乎', [6, 7], 480), 0, '整行放得下');
});

it('命中在省略号后面：开头换成「…」，从命中往前尽量多留字，命中和后面几个字露出来', () => {
  const t = ten.repeat(5) + '知乎';          // 52 个汉字，命中在最后
  const from = clip(t, [50, 51], 480);
  eq(from, 23, '「…」占 16，留 29 个字');
  ok(16 + len(t.slice(from)) <= 480, '截完放得下');
  ok(16 + len(t.slice(from - 1)) > 480, '再多留一个字就放不下（前面的字留得最多）');
});

it('宽字母（黑盒 12-06 复现）：43 个 W + needle，按真宽度截；旧的按字估（W 也算 8.8）会以为放得下、不截', () => {
  const t = 'W'.repeat(43) + ' needle';
  const hits = [44, 45, 46, 47, 48, 49];
  const from = clip(t, hits, 477);
  ok(from > 0 && from <= 44, '截了，没截过命中：' + from);
  ok(16 + len(t.slice(from)) <= 477, '截完 needle 整个放得下');
  ok(16 + len(t.slice(from - 1)) > 477, '前面的字留得最多');
  const guess = (a, b) => (b - a) * 8.8;   // 旧的估法：拉丁字母一律 0.55 个字宽
  eq(L.clipFrom(t, hits, 477, guess, 16), 0, '旧估法以为放得下');
});

it('命中后面至少露 4 个字：后面的字太长时不往后硬塞', () => {
  const t = ten.repeat(3) + '知乎' + ten.repeat(3);   // 命中在第 30、31 个字，后面还有 30 个字
  const from = clip(t, [30, 31], 320);
  ok(from > 0 && from <= 30);
  ok(16 + len(t.slice(from, 36)) <= 320, '命中和后面 4 个字放得下');
});

it('命中这一段本身就放不下：第一个命中看得见就不截，看不见就从它开始', () => {
  const t = ten.repeat(6);                    // 60 个字
  const span = (a, n) => Array.from({ length: n }, (_, k) => a + k);
  eq(clip(t, span(30, 30), 320), 30, '第一个命中在后面：从它开始');
  eq(clip(t, [2, 50], 480), 0, '散开、跨得太远，第一个命中本来就看得见：不截');
});

it('不从 emoji 的一对代理字中间断开', () => {
  const t = '😀'.repeat(30) + '知乎';          // emoji 占两个下标：偶数是前半、奇数是后半
  const from = clip(t, [60, 61], 164.8);       // 按宽度算会停在 47（后半个），要往后挪到 48
  eq(from, 48);
  ok(!/[\udc00-\udfff]/.test(t[from]), '开头不是后半个代理字');
});

it('没有命中、宽度量不到：不截', () => {
  eq(clip('随便', [], 160), 0);
  eq(clip(ten.repeat(5), [40], 0), 0);
  eq(clip(ten.repeat(5), [40], NaN), 0);
});

T.section('渲染后截头 fitHits');

// 假的 .nm：子节点是字和 <b>；measure 换成上面的字宽表
const text = (s) => ({ nodeType: 3, nodeName: '#text', textContent: s });
const bold = (s) => ({ nodeType: 1, nodeName: 'B', textContent: s });
const nm = (kids, clientWidth) => ({ childNodes: kids, clientWidth, innerHTML: null });
const fit = (...els) => L.fitHits({ querySelectorAll: () => els }, () => len);

it('宽字母长标题：开头换成「…」，needle 露出来、照旧加粗，截完放得下', () => {
  const el = nm([text('W'.repeat(43) + ' '), bold('needle')], 477);
  fit(el);
  ok(/^…W+ <b>needle<\/b>$/.test(el.innerHTML), el.innerHTML);
  ok(len(el.innerHTML.replace(/<\/?b>/g, '')) <= 476, '量出来放得下（留 1 px）');
});

it('canvas 量少了（网页字体还没载好）：按页面实际排出来的宽度放大，照样截', () => {
  const t = 'W'.repeat(43) + ' ';
  const el = nm([text(t), bold('needle')], 477);
  el.scrollWidth = Math.ceil(len(t + 'needle'));   // 页面上实际有多宽
  L.fitHits({ querySelectorAll: () => [el] }, () => (s) => len(s) / 2);   // canvas 只量出一半
  ok(/^…W+ <b>needle<\/b>$/.test(el.innerHTML), el.innerHTML);
});

it('整个放得下、没有命中、名字里有别的元素、宽度量不到：都不动', () => {
  const fits = nm([text('Hammer'), bold('spoon')], 400);
  const noHit = nm([text('W'.repeat(80))], 300);
  const other = nm([text('W'.repeat(80)), { nodeType: 1, nodeName: 'SPAN', textContent: 'x' }, bold('y')], 300);
  const hidden = nm([text('W'.repeat(80)), bold('needle')], 0);
  fit(fits, noHit, other, hidden);
  ok([fits, noHit, other, hidden].every((el) => el.innerHTML === null));
});

it('量字宽用粗体：选中的行主名变粗体，粗体放得下两种状态都放得下', () => {
  eq(L.boldFont({ fontSize: '16px', fontFamily: '-apple-system, "PingFang SC"' }), '700 16px -apple-system, "PingFang SC"');
});

T.done();

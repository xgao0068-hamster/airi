// PRO-431 启动器速查屏：主搜索空框打「?」（或「？」）、⌘/、命令「速查」进来；五组都从登记的东西生成（插件没加载它那几行就没有）；
// 回车只带你过去（前缀进那一屏、示例和命令名填进主搜索、说明行不做事）；「直接打」的每条示例填进主搜索后第一行是它声明的那种行，
// 示例和实现一旦对不上这里就红。主搜索应用行的底栏在「c t f k m 空格 只搜一类」后面加了「? 速查」。node 跑，真的键盘处理、真的插件。
// 整个文件在旧代码上都会失败（旧代码没有速查屏）。
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const T = require('../../test/framework.js');
const { it, eq, ok, has } = T;

const noop = () => {};
const sent = [];
const handlers = {};
function element() {
  const kids = new Map();
  const el = {
    value: '', innerHTML: '', textContent: '', hidden: false, placeholder: '', style: {}, dataset: {},
    classList: { add: noop, remove: noop, toggle: noop, contains: () => false },
    focus: noop, select: noop, addEventListener(name, fn) { this[name] = fn; },
    querySelector(sel) { if (!kids.has(sel)) kids.set(sel, element()); return kids.get(sel); },
    querySelectorAll: () => [],
    contains: () => true,
  };
  Object.defineProperty(el, 'firstChild', { get() { return el.querySelector(':first'); } });
  return el;
}
const doc = element();
const context = vm.createContext({
  performance, URL, console: { log: noop, warn: noop, error: noop },
  document: {
    readyState: 'loading', documentElement: doc, getElementById: (id) => doc.querySelector('#' + id),
    querySelector: (n) => doc.querySelector(n), addEventListener: (name, fn) => { handlers[name] = fn; },
  },
  window: { webkit: { messageHandlers: { launcher: { postMessage: (m) => sent.push(m) } } } },
  setInterval: noop, setTimeout: noop, clearTimeout: noop, requestAnimationFrame: noop, getComputedStyle: () => ({}),
});
// 不加载 launcher-procs：它的「k 空格」「⌥⌘↩」在速查里就不该出现
const PARTS = ['launcher.js', '../launcher-clipboard/part.js', '../launcher-browser/part.js', '../launcher-files/part.js',
  '../launcher-player/part.js', '../launcher-color/part.js', '../launcher-daily/part.js', '../launcher-fx/part.js', '../launcher-terminal/part.js'];
for (const src of PARTS) vm.runInContext(fs.readFileSync(path.join(__dirname, src), 'utf8'), context, { filename: src });
handlers.DOMContentLoaded();

const C = context.window.launcherCore;
const launcher = context.window.launcher;
const input = doc.querySelector('#q');
const hk = doc.querySelector('#hk');
const body = doc.querySelector('#body');
const FX = { sources: [{ name: '测试', date: '2026-12-01', base: 'USD', rates: { CNY: 7.1, AUD: 1.5 } }] };
const fresh = (o) => { sent.length = 0; launcher.open(Object.assign({ fx: FX }, o || {})); };
const type = (v) => { input.value = v; input.input(); };
const key = (k, o) => handlers.keydown(Object.assign({ key: k, preventDefault: noop }, o || {}));
const all = () => Array.from({ length: C.rows() }, (_, n) => C.row(n));
const says = () => all().map((r) => r.help && r.help.say);
const heads = () => Array.from(body.innerHTML.matchAll(/<div class="hd"[^>]*>([^<]*)<\/div>/g), (m) => m[1]);
const cmdSlash = (o) => key('/', Object.assign({ code: 'Slash', metaKey: true }, o || {}));

T.section('入口');

it('主搜索空框打「?」或「？」进速查，框清空、前缀写「速查」', () => {
  for (const q of ['?', '？']) {
    fresh();
    type(q);
    eq(C.mode(), 'help', q);
    eq(C.query(), '', q);
    eq(doc.querySelector('#pre').textContent, '速查');
  }
});

it('整框不只一个「?」的不进（?abc）', () => {
  fresh();
  type('?abc');
  eq(C.mode(), null);
});

it('空框 ⌫ 退回主搜索并还回「?」（全角就还全角），接着打字不再进速查；删光再打「?」照样进', () => {
  fresh();
  type('?');
  key('Backspace');
  eq(C.mode(), null);
  eq(C.query(), '?');
  type('?a');
  eq(C.mode(), null, '还回来以后接着打字：搜以 ? 开头的字');
  type('');
  type('?');
  eq(C.mode(), 'help', '删光再打一次');
  fresh();
  type('？');
  key('Backspace');
  eq(C.query(), '？');
});

it('⌘/ 进出速查（认物理键，中文输入法下 key 是「、」也算）；⌘⇧/ 不接；从前缀那屏也能进', () => {
  fresh();
  cmdSlash();
  eq(C.mode(), 'help');
  cmdSlash();
  eq(C.mode(), null, '再按一次回到全部');
  cmdSlash({ key: '、' });
  eq(C.mode(), 'help', '拼音输入法下的 ⌘/');
  fresh();
  cmdSlash({ key: '?', shiftKey: true });
  eq(C.mode(), null, '⌘⇧/ 是系统帮助菜单');
  type('t ');
  eq(C.mode(), 'tabs');
  cmdSlash();
  eq(C.mode(), 'help');
});

it('命令「速查」：打「帮助」找得到，回车进速查', () => {
  fresh();
  type('帮助');
  const n = all().findIndex((r) => r.kind === 'cmd' && r.cmd.id === 'help');
  ok(n >= 0, '主搜索里有「速查」这一行');
  C.act(n, null);
  eq(C.mode(), 'help');
});

it('Esc 回到全部', () => {
  fresh();
  type('?');
  key('Escape');
  eq(C.mode(), null);
  eq(C.query(), '');
});

T.section('五组从登记的东西生成');

it('只搜一类：按 c t f k m 的顺序列已登记的前缀，带插件写的说明；没加载的插件（结束进程）没有', () => {
  fresh();
  type('?');
  const pre = all().filter((r) => r.help.at === 'pre');
  eq(pre.map((r) => r.help.say).join(','), 'c 空格,t 空格,f 空格,m 空格');
  eq(pre[1].help.what, '开着的标签页，打了字再搜书签和历史');
  ok(!says().includes('k 空格'));
  ok(!says().includes('⌥⌘↩'), '结束进程那屏的键也没有');
});

it('直接打、按键、命令：核心的、插件 help 声明的、命令表里的都在；速查自己不列', () => {
  fresh();
  type('?');
  const s = says();
  for (const x of ['2*(3+4)', '100 usd', '25m 收衣服', '北京 3pm', '音量 40', 'github.com', '⌘1–9', '⌘⌫', '⌘R', '⌘/', 'Esc',
    '清空废纸篓', '日程', '取色', '在这里开命令行', '蓝牙、显示器…']) ok(s.includes(x), '有「' + x + '」');
  ok(!s.includes('速查'));
  eq(heads().join(','), '只搜一类,直接打,按键,命令', '没有别处时不出那一组');
});

it('别处：Lua 随 open 给了才有，排在按键和命令之间', () => {
  fresh({ elsewhere: [{ say: '按住右 ⌥', what: '说话，松开去做' }, { say: '叫「夏目」', what: '不按键，弹出命令那一屏' }] });
  type('?');
  const el = all().filter((r) => r.help.at === 'else').map((r) => r.help.say);
  eq(el.join(','), '按住右 ⌥,叫「夏目」');
  eq(heads().join(','), '只搜一类,直接打,按键,别处,命令');
  fresh();
  type('?');
  ok(!says().includes('按住右 ⌥'), '下一次呼出没给就没有');
});

it('打字筛选：写法、说明、别名都认；对不上的写一行「没有对得上的」', () => {
  fresh();
  type('?');
  type('汇率');
  eq(C.row(0).help.say, '100 usd');
  ok(all().every((r) => r.help.at !== 'pre'));
  type('鳄鱼饺子');
  eq(C.rows(), 0);
  has(body.innerHTML, '没有对得上的');
});

it('版式：命令表的命令名字整行放、组名在右边类别列；别的组「写法」「说明」分两栏', () => {
  fresh();
  type('?');
  type('清空废纸篓');
  has(body.innerHTML, '<div class="r" data-k="1" data-i="0" style="--k:0"><span class="ix"></span><span class="tx"><span class="nm tt">清空废纸篓</span></span><span class="kd">系统</span></div>');
  type('命令行');
  eq(C.row(0).help.say, '在这里开命令行');
  has(body.innerHTML, '<div class="r help" data-k="1"');
  has(body.innerHTML, '<span class="hs">在这里开<b>命令行</b></span><span class="hw">Warp 开在最上层访达窗口的文件夹</span>', '写法里的命中不在开头，照样标');
});

T.section('回车只带你过去');

it('只搜一类那行：进那一屏', () => {
  fresh();
  type('?');
  type('标签页');
  eq(C.row(0).help.say, 't 空格');
  has(hk.innerHTML, '<b>↩</b>进去');
  key('Enter');
  eq(C.mode(), 'tabs');
  eq(C.query(), '');
});

it('直接打那行：回主搜索把示例填好，第一行就是它的结果', () => {
  fresh();
  type('?');
  type('汇率');
  has(hk.innerHTML, '<b>↩</b>试一下');
  key('Enter');
  eq(C.mode(), null);
  eq(C.query(), '100 usd');
  eq(C.row(0).kind, 'fx');
});

it('每条带 kind 的示例：在速查里选中它按 ↩，回到主搜索、框里是示例，第一行是声明的那种行（示例和实现对不上就红）', () => {
  fresh();
  type('?');
  const list = all().map((r) => r.help).filter((h) => h.kind);
  ok(list.length >= 8, '计算、网址、汇率、计时、时区、保持唤醒、音量、开命令行：' + list.length);
  for (const h of list) {
    fresh();
    type('?');
    const n = all().findIndex((r) => r.help.at === h.at && r.help.say === h.say);
    ok(n >= 0, h.say + ' 在速查里');
    C.act(n, null);
    eq(C.mode(), null, h.say);
    eq(C.query(), h.fill, h.say + ' 填进了主搜索');
    ok(C.rows() > 0, h.say + ' 有结果');
    eq(C.row(0).kind, h.kind, '「' + h.say + '」填进主搜索后第一行');
  }
});

it('命令那几行：填进主搜索就能找到那条命令；收不回的（清空废纸篓）在速查里按回车只填字，不执行', () => {
  fresh();
  type('?');
  const cmds = all().map((r) => r.help).filter((h) => h.at === 'cmd' && h.fill && !h.kind && h.fill !== '蓝牙');
  ok(cmds.length > 10, '命令表里的命令都在：' + cmds.length);
  for (const h of cmds) {
    fresh();
    type(h.fill);
    ok(all().some((r) => r.kind === 'cmd' && r.cmd.name === h.fill), '「' + h.fill + '」填进去找得到');
  }
  fresh();
  type('?');
  type('清空废纸篓');
  const n = all().findIndex((r) => r.help.say === '清空废纸篓');
  ok(n >= 0);
  sent.length = 0;
  C.act(n, null);
  ok(!sent.some((m) => m.type === 'sys'), '没有发清空的消息');
  eq(C.mode(), null);
  eq(C.query(), '清空废纸篓');
});

it('按键、别处这种说明行：回车不做事，底栏写「只是说明」', () => {
  fresh({ elsewhere: [{ say: '按住右 ⌥', what: '说话，松开去做' }] });
  type('?');
  type('先退一层');
  eq(C.row(0).help.say, 'Esc');
  has(hk.innerHTML, '只是说明');
  sent.length = 0;
  key('Enter');
  eq(C.mode(), 'help', '还在速查');
  ok(sent.every((m) => m.type === 'log'), '只记了日志');
});

T.section('主搜索里插件自己画的命令行也标命中（黑盒 12-06 A6）');

it('打「废纸」：清空废纸篓、打开废纸篓（日常插件自己画的行）标出「废纸」；按过一次 ↩ 换成「再按一次」的那行不动', () => {
  fresh();
  type('废纸');
  const html = (name) => { const r = all().find((x) => x.kind === 'cmd' && x.cmd.name === name); return r && r.html; };
  eq(html('清空废纸篓'), '清空<b>废纸</b>篓');
  eq(html('打开废纸篓'), '打开<b>废纸</b>篓');
  has(body.innerHTML, '<span class="nm tt">清空<b>废纸</b>篓</span>', '画到页面上的也是');
  const n = all().findIndex((x) => x.kind === 'cmd' && x.cmd.name === '清空废纸篓');
  sent.length = 0;
  C.act(n, null);
  ok(!sent.some((m) => m.type === 'sys'), '收不回的第一次 ↩ 只是确认');
  const armed = all().find((x) => x.armed);
  ok(armed, '换成了确认的那行');
  eq(armed.html, '再按一次 ↩ 清空废纸篓');
  key('Escape');
});

it('换了字的插件行：保持唤醒开着时显示「关掉保持唤醒」，不套命令名的高亮；没开着时显示的就是命令名，照样标', () => {
  const row = () => all().find((x) => x.kind === 'cmd' && /^(关掉)?保持唤醒$/.test(x.cmd.name));
  fresh();
  type('唤醒');
  eq(row().html, '保持<b>唤醒</b>');
  fresh({ awake: { till: 0 } });
  type('唤醒');
  eq(row().html, '关掉保持唤醒');
});

T.section('底栏');

it('主搜索应用行：「c t f k m 空格 只搜一类」原样留着，后面加「? 速查」；前缀那屏不加', () => {
  launcher.setApps([{ path: '/Applications/Calculator.app', name: 'Calculator', bundleID: 'com.apple.calculator' }]);
  fresh();
  type('calcul');
  eq(C.row(0).kind, 'app');
  has(hk.innerHTML, '<em><b>c t f k m 空格</b>只搜一类</em><em><b>?</b>速查</em>');
});

T.done();

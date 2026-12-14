// 聊天卡的输入框（#156，照 Undersong 2026-11-20「说话和输入」）：plugins/natsume-chat/chat.html。
// 多行输入框：回车换行，⌘↩ 或「发送」才发；中文输入法选字不发。按住话筒说的字插到开始录音时的光标或选区，可以录好几段、撤销刚插进去的一段；
// 录音中 Esc / 「取消这段」只丢这一段；转写回来前改过框里的字就问插在哪；没有倒计时、没有任何自动发。
// 录音本身在 Lua（chat.lua → natsume-listen/chatvoice.lua），这里替 Lua 调 window.chat.voice(事件)。
// node 跑，不用网页应用：很小的假 DOM，时钟和计时器自己拨。
'use strict';
const fs = require('fs');
const path = require('path');
const vm = require('vm');
const T = require('../../test/framework.js');
const { it, eq, same, ok, has } = T;

const html = fs.readFileSync(path.join(__dirname, 'chat.html'), 'utf8');
const src = html.slice(html.lastIndexOf('<script>') + 8, html.lastIndexOf('</script>'));

function boot() {
  const els = {}, docOn = {}, winOn = {}, posted = [];
  const el = (id) => ({
    id, innerHTML: '', textContent: '', value: '', hidden: false, className: '', scrollTop: 0, scrollHeight: 20, clientHeight: 20,
    selectionStart: 0, selectionEnd: 0, on: {}, style: {}, dataset: {},
    setSelectionRange(a, b) { this.selectionStart = a; this.selectionEnd = b; },
    addEventListener(t, f) { (this.on[t] = this.on[t] || []).push(f); }, focus() { this.focused = (this.focused || 0) + 1; }, setPointerCapture() {},
    getBoundingClientRect() { return { height: 100 }; }, querySelectorAll() { return []; },
  });
  // 时长节点 #vsdur 像真 DOM 那样：状态行每写一次 innerHTML 就换成新的一个（旧的不在页面上了），写的内容里没有它就找不到
  const document = { getElementById: (id) => (id === 'vsdur' ? els.vsdur || null : els[id] || (els[id] = el(id))),
    addEventListener(t, f) { (docOn[t] = docOn[t] || []).push(f); } };
  let now = 1000;
  // html：状态行整块重画了几次；durs：每次改时长的字 [时刻, 字, 改的是第几代节点, 当时页面上是第几代（0 是没有）]
  const R = { html: 0, gen: 0, cur: 0, durs: [] };
  const vsEl = (els.vs = el('vs'));
  let vsHtml = '';
  Object.defineProperty(vsEl, 'innerHTML', { get: () => vsHtml, set: (v) => {
    vsHtml = v; R.html++;
    const m = /id="vsdur">([^<]*)</.exec(v);
    if (!m) { delete els.vsdur; R.cur = 0; return; }
    const g = (R.cur = ++R.gen), d = el('vsdur');
    let t = m[1];
    Object.defineProperty(d, 'textContent', { get: () => t, set: (x) => { t = x; R.durs.push([now, x, g, R.cur]); } });
    els.vsdur = d;
  } });
  const timers = [];
  const add = (f, ms, every) => { timers.push({ f, at: now + ms, ms, every, on: true }); return timers.length; };
  const stop = (i) => { if (timers[i - 1]) timers[i - 1].on = false; };
  const sandbox = {
    window: { addEventListener(t, f) { (winOn[t] = winOn[t] || []).push(f); } }, document, console, Date: { now: () => now },
    ResizeObserver: class { observe() {} },
    setInterval: (f, ms) => add(f, ms, true), clearInterval: stop, setTimeout: (f, ms) => add(f, ms, false), clearTimeout: stop,
    getComputedStyle: () => ({}), innerHeight: 600,
    webkit: { messageHandlers: { chat: { postMessage: (m) => posted.push(JSON.parse(JSON.stringify(m))) } } },
  };
  sandbox.globalThis = sandbox;
  vm.createContext(sandbox);
  vm.runInContext(src, sandbox, { filename: 'chat.html' });
  const $ = (id) => document.getElementById(id);
  const q = $('q');
  const fire = (node, t, ev) => (node.on[t] || []).forEach((f) => f(ev || {}));
  const ev = (k, o = {}) => Object.assign({ key: k, isComposing: false, keyCode: 0, metaKey: false, ctrlKey: false, prevented: false,
    preventDefault() { this.prevented = true; } }, o);
  const P = {
    chat: sandbox.window.chat, q, $, posted, fire, docOn, winOn,
    sent: () => posted.filter((m) => m.type === 'send'),
    mics: () => posted.filter((m) => m.type === 'mic'),
    // 在输入框里按一个键（先到输入框，再冒泡到 document）；返回事件，看有没有 preventDefault
    key(k, o = {}) { const e = ev(k, o); fire(q, 'keydown', e); (docOn.keydown || []).forEach((f) => f(e)); return e; },
    // 像用户打字：替换选区、光标挪到后面、发 input
    type(s) {
      const a = q.selectionStart, b = q.selectionEnd;
      q.value = q.value.slice(0, a) + s + q.value.slice(b);
      q.selectionStart = q.selectionEnd = a + s.length;
      fire(q, 'input', {});
    },
    caret(a, b = a) { q.selectionStart = a; q.selectionEnd = b; },
    // i：状态行里第几条（识别建议的「换上 / 撤销」带 data-i）
    act(name, i) { fire($('vs'), 'click', { target: { closest: () => ({ dataset: i == null ? { act: name } : { act: name, i: String(i) } }) }, preventDefault() {} }); },
    vs: () => ($('vs').hidden ? '' : $('vs').innerHTML),
    now: () => now, R,
    live: () => timers.filter((t) => t.on).length,   // 还挂着的计时器
    pass(ms) {
      const until = now + ms;
      for (;;) {
        const t = timers.filter((x) => x.on && x.at <= until).sort((x, y) => x.at - y.at)[0];
        if (!t) break;
        now = t.at;
        if (t.every) t.at += t.ms; else t.on = false;
        t.f();
      }
      now = until;
    },
    // 替 Lua 走完一段：按下 → 满 0.4 秒开始收音 → 实时预览 → 松手转写 → 最终稿
    seg(n, text, o = {}) {
      P.chat.voice({ seg: n, state: 'arming', src: o.src || 'mic' });
      P.chat.voice({ seg: n, state: 'recording', src: o.src || 'mic' });
      if (o.live) P.chat.voice({ seg: n, state: 'live', text: o.live });
      P.chat.voice({ seg: n, state: 'transcribing' });
      if (o.between) o.between();
      if (text != null) P.chat.voice({ seg: n, state: 'final', text });
    },
  };
  P.chat.render({ title: '09:00', rows: [] });
  posted.length = 0;
  return P;
}

T.section('聊天卡 · 多行输入框和发送');

it('回车是换行，不发也不拦（textarea 自己换行）；⌘↩ 才发，Ctrl+↩ 也发', () => {
  const P = boot();
  P.type('第一行');
  const e = P.key('Enter');
  ok(!e.prevented, '回车交给输入框换行');
  eq(P.sent().length, 0, '回车不发');
  P.type('\n第二行');
  P.key('Enter', { metaKey: true });
  same(P.sent(), [{ type: 'send', text: '第一行\n第二行' }]);
  eq(P.q.value, '', '发出去框就空了');
  P.type('再来');
  P.key('Enter', { ctrlKey: true });
  eq(P.sent().length, 2);
});

it('点「发送」也发；只发框里看得到的字；空着不发', () => {
  const P = boot();
  P.fire(P.$('send'), 'click', { preventDefault() {} });
  eq(P.sent().length, 0, '空着不发');
  P.type('  明天几点  ');
  P.fire(P.$('send'), 'click', { preventDefault() {} });
  same(P.sent(), [{ type: 'send', text: '明天几点' }]);
});

it('中文输入法还在选字：回车、⌘↩ 都不发', () => {
  const P = boot();
  P.type('nihao');
  P.key('Enter', { isComposing: true });
  P.key('Enter', { keyCode: 229 });
  P.key('Enter', { metaKey: true, isComposing: true });
  eq(P.sent().length, 0);
  eq(P.q.value, 'nihao');
});

T.section('聊天卡 · 按住说话插到光标处（验收 1）');

it('手打半句、光标放中间，录两次：两段都插在当时的光标处，按住、松手、转写好都不发', () => {
  const P = boot();
  P.type('我想问天气');
  P.caret(3);                                       // 「我想问|天气」
  P.seg(1, '明天的', { live: '明天' });
  eq(P.q.value, '我想问明天的天气');
  eq(P.q.selectionStart, 6, '光标在插进去的字后面');
  has(P.vs(), '说完了 · 看一眼再发送');
  has(P.vs(), '撤销这段');
  P.seg(2, '上海');
  eq(P.q.value, '我想问明天的上海天气');
  eq(P.sent().length, 0, '一直没发');
  ok(!P.posted.some((m) => m.type === 'remind' || m.type === 'close'), '也没做别的');
});

it('有选区时替换选中的字；框角标签写这次按住会怎样', () => {
  const P = boot();
  P.type('今天去北京');
  P.caret(3, 5);
  P.fire(P.q, 'select', {});
  eq(P.$('tag').textContent, '按住说 · 替换选中的');
  P.seg(1, '上海');
  eq(P.q.value, '今天去上海');
});

it('实时转写只是预览：在状态行，不进框', () => {
  const P = boot();
  P.type('前面');
  P.chat.voice({ seg: 1, state: 'arming', src: 'mic' });
  P.chat.voice({ seg: 1, state: 'recording', src: 'mic' });
  has(P.vs(), '正在收音');
  P.chat.voice({ seg: 1, state: 'live', text: '预览的字' });
  has(P.vs(), '预览的字');
  eq(P.q.value, '前面');
  P.pass(2100);
  eq(P.$('vsdur').textContent, '0:02', '计时');
});

// PRO-527：录音计时对齐到整秒（从开始收音那一刻算），每秒只换时长那个节点的字，不整块重画状态行。
// 旧代码每 250 毫秒整块重画一次（innerHTML 一秒写 4 次），时长节点不存在：下面三条在旧代码上都会失败。
// 从现在起状态行重画几次、时长改了哪些字（[离开始收音几秒, 字]）；改的不是页面上当前那个节点就报错
function watch(P) {
  const h0 = P.R.html, n0 = P.R.durs.length;
  return {
    html: () => P.R.html - h0,
    durs(t0) {
      const d = P.R.durs.slice(n0);
      d.forEach(([, v, g, cur]) => eq(g, cur, '「' + v + '」写到了已经不在页面上的旧节点'));
      return d.map(([t, v]) => [Math.floor((t - t0) / 1000), v]);
    },
    at: (t0) => P.R.durs.slice(n0).map(([t]) => (t - t0) % 1000),
  };
}

it('录音计时：每过一个整秒换一次时长的字，状态行不重画', () => {
  const P = boot();
  P.pass(337);                                   // 开始收音的时刻不在整秒上
  P.chat.voice({ seg: 1, state: 'arming', src: 'mic' });
  P.chat.voice({ seg: 1, state: 'recording', src: 'mic' });
  const t0 = P.now();
  has(P.vs(), '正在收音 <span id="vsdur">0:00</span>');
  const W = watch(P);
  P.pass(3500);
  eq(W.html(), 0, '只录音、没有新事件时状态行一次都不重画');
  same(W.durs(t0), [[1, '0:01'], [2, '0:02'], [3, '0:03']], '一秒一次，不跳秒、不重复');
  ok(W.at(t0).every((ms) => ms < 50), '对齐到开始收音后的整秒（不早到、晚不过 50 毫秒）');
});

it('录音中来了实时预览（状态行整块重画、时长节点换了新的）：新节点接着走，还是一秒一次', () => {
  const P = boot();
  P.chat.voice({ seg: 1, state: 'arming', src: 'mic' });
  P.chat.voice({ seg: 1, state: 'recording', src: 'mic' });
  const t0 = P.now();
  P.pass(1500);
  const gen = P.R.cur;
  P.chat.voice({ seg: 1, state: 'live', text: '预览' });
  ok(P.R.cur > gen, '重画后页面上是新的时长节点');
  has(P.vs(), '正在收音 <span id="vsdur">0:01</span>', '重画时写的是当时的时长');
  has(P.vs(), '预览');
  const W = watch(P);
  P.pass(2000);
  eq(W.html(), 0);
  same(W.durs(t0), [[2, '0:02'], [3, '0:03']], '改的是新节点（缓存旧节点会在上面报错）');
  eq(P.live(), 1, '只有一个计时器在走');
  P.chat.voice({ seg: 1, state: 'live', text: '预览更长' });
  P.pass(1000);
  same(W.durs(t0), [[2, '0:02'], [3, '0:03'], [4, '0:04']], '再来一次预览也一样');
});

it('松手转写、取消以后计时就停：不再有计时器，时长的字也不再改', () => {
  const P = boot();
  P.chat.voice({ seg: 1, state: 'arming', src: 'mic' });
  P.chat.voice({ seg: 1, state: 'recording', src: 'mic' });
  P.pass(1200);
  P.chat.voice({ seg: 1, state: 'transcribing' });
  eq(P.live(), 0, '转写中当下就没有计时器');
  let W = watch(P);
  P.pass(3000);
  eq(W.durs(0).length, 0, '转写中时长不再改');
  P.chat.voice({ seg: 1, state: 'final', text: '好' });
  P.chat.voice({ seg: 2, state: 'arming', src: 'mic' });
  P.chat.voice({ seg: 2, state: 'recording', src: 'mic' });
  eq(P.live(), 1, '新的一段只起一个');
  P.pass(1500);
  P.act('cancel');
  eq(P.live(), 1, '取消当下：只剩「这段不要了」提示自己收起的那个计时器');
  W = watch(P);
  P.pass(3000);
  eq(W.durs(0).length, 0, '取消以后时长不再改');
  eq(P.live(), 0, '提示收起以后一个计时器都没有');
});

it('撤销这段：只拿掉刚插进去的一段，前面的字和前一段留着；再撤销拿掉前一段', () => {
  const P = boot();
  P.type('手打');
  P.seg(1, '第一段');
  P.seg(2, '第二段');
  eq(P.q.value, '手打第一段第二段');
  P.act('undo');
  eq(P.q.value, '手打第一段');
  P.act('undo');
  eq(P.q.value, '手打');
  P.act('undo');
  eq(P.q.value, '手打', '手打的字撤不掉');
});

it('⌘Z 和「撤销这段」一样；之后又打过字，⌘Z 交给输入框自己', () => {
  const P = boot();
  P.seg(1, '说的字');
  const e = P.key('z', { metaKey: true });
  ok(e.prevented);
  eq(P.q.value, '');
  P.seg(2, '又说');
  P.type('打字');
  const e2 = P.key('z', { metaKey: true });
  ok(!e2.prevented, '打过字了：网页应用自己的撤销');
  eq(P.q.value, '又说打字');
});

it('转写回来前改了框里的字：不直接插，问插在哪；改在前面时「原来的位置」跟着挪，手改的字留着', () => {
  const P = boot();
  P.type('ABC');
  P.caret(3);
  P.seg(1, '说的', {
    between() { P.caret(0); P.type('前'); },   // 转写中在最前面打了一个字
  });
  eq(P.q.value, '前ABC', '没自己插');
  has(P.vs(), '插在哪');
  has(P.vs(), '插在原来的位置');
  P.act('here0');
  eq(P.q.value, '前ABC说的');
  eq(P.sent().length, 0);
});

it('改在录音位置里面（选区被改掉）：没有「原来的位置」，只能插在光标处或不要', () => {
  const P = boot();
  P.type('一二三四');
  P.caret(1, 3);
  P.seg(1, '替换', { between() { P.caret(1, 3); P.type('X'); } });
  eq(P.q.value, '一X四');
  ok(!P.vs().includes('插在原来的位置'));
  P.caret(0);
  P.act('here');
  eq(P.q.value, '替换一X四');
});

it('「不要这段」、Esc 丢掉等着插的那段，框里不动', () => {
  const P = boot();
  P.type('A');
  P.seg(1, '不要', { between() { P.type('B'); } });
  P.act('drop');
  eq(P.q.value, 'AB');
  P.seg(2, '也不要', { between() { P.type('C'); } });
  P.key('Escape');
  eq(P.q.value, 'ABC');
  ok(!P.posted.some((m) => m.type === 'close'), 'Esc 先丢这段，不收卡');
});

it('转写中叫夏目插进一句、盖掉了录音时选中的字：那段没有「插在原来的位置」，不会删错字（Codex 复现）', () => {
  const P = boot();
  P.type('abcd');
  P.caret(1, 3);                                    // 选中 bc 录音
  P.seg(1, '转写', { between() { P.chat.insert({ text: 'hello' }); } });
  eq(P.q.value, 'a hello d', '英文挨着时空一格');
  has(P.vs(), '插在哪');
  ok(!P.vs().includes('插在原来的位置'), '原来的位置被盖掉了：不给');
  P.act('here0');
  eq(P.q.value, 'a hello d', '点了也不动');
  P.caret(9);
  P.act('here');
  eq(P.q.value, 'a hello d转写');
});

it('转写中按 ⌘Z 撤掉前一段：这段记下的位置跟着挪，插回原来的位置不删手打的字（验收预核对复现）', () => {
  const P = boot();
  P.type('我想问天气怎么样');
  P.caret(3);
  P.seg(1, '明天');
  eq(P.q.value, '我想问明天天气怎么样');
  P.caret(5, 7);                                    // 选中「天气」再录
  P.seg(2, '温度', { between() { P.key('z', { metaKey: true }); } });
  eq(P.q.value, '我想问天气怎么样', '⌘Z 撤掉了「明天」');
  P.act('here0');
  eq(P.q.value, '我想问温度怎么样');
});

it('两段都要问插在哪：排队一段段问，前一段不丢；等着的也进草稿', () => {
  const P = boot();
  P.type('A');
  P.seg(1, '第一段', { between() { P.type('B'); } });
  P.seg(2, '第二段', { between() { P.type('C'); } });
  has(P.vs(), '第一段');
  has(P.vs(), '后面还有 1 段');
  same(P.posted.filter((m) => m.type === 'draft').pop().pend, ['第一段', '第二段']);
  P.act('here');
  eq(P.q.value, 'ABC第一段');
  has(P.vs(), '第二段');
  P.act('here');
  eq(P.q.value, 'ABC第一段第二段');
  same(P.posted.filter((m) => m.type === 'draft').pop().pend, []);
});

it('重载回来：没挑位置的那几段跟草稿一起放回来（只能插在光标处或不要）', () => {
  const P = boot();
  P.chat.setDraft({ text: '草稿', pend: ['等着的'] });
  eq(P.q.value, '草稿');
  has(P.vs(), '等着的');
  ok(!P.vs().includes('插在原来的位置'));
  P.act('here');
  eq(P.q.value, '草稿等着的');
});

it('位置作废以后字又改回原样（输入框自己的撤销）：不再直接插，要问插在哪，不盖掉别的字（验收复核 1）', () => {
  const P = boot();
  P.type('甲乙丙');
  P.caret(1, 2);                                    // 选中「乙」录音
  P.seg(1, '转', { between() {
    P.caret(0); P.type('新');                       // 开头插「新」：位置挪到「乙」
    P.caret(2, 3); P.type('丁');                    // 把「乙」换成「丁」：位置作废
    P.q.value = '甲乙丙'; P.caret(1, 2); P.fire(P.q, 'input', {});   // 输入框自己的撤销回到原样
  } });
  eq(P.q.value, '甲乙丙', '没有直接插');
  has(P.vs(), '插在哪');
  ok(!P.vs().includes('插在原来的位置'));
});

it('有重复的字时，程序插入后位置照样算对（按确切改动的区间挪，不靠比对猜）（验收复核 2）', () => {
  const P = boot();
  P.type('甲甲乙');
  P.caret(1, 2);                                    // 选中第二个「甲」录音
  P.seg(1, '转', { between() { P.caret(0, 0); P.chat.insert({ text: '甲' }); } });
  eq(P.q.value, '甲甲甲乙');
  P.act('here0');
  eq(P.q.value, '甲甲转乙');
});

it('等着挑位置的那段，原来的位置被改掉时马上不再显示「插在原来的位置」（Codex）', () => {
  const P = boot();
  P.type('一二三');
  P.caret(1, 2);
  P.seg(1, '说的', { between() { P.caret(3); P.type('四'); } });
  has(P.vs(), '插在原来的位置');
  P.caret(1, 2); P.type('X');                       // 改到原来的位置里面
  ok(!P.vs().includes('插在原来的位置'), '不用等下一次重画');
});

it('有段在等挑位置时新的一段出错：错误说明和「插在哪」都看得到（Codex）', () => {
  const P = boot();
  P.type('A');
  P.seg(1, '等着的', { between() { P.type('B'); } });
  P.chat.voice({ seg: 2, state: 'arming', src: 'mic' });
  P.chat.voice({ seg: 2, state: 'error', title: '麦克风起不来', why: '录音进程没起来' });
  has(P.vs(), '麦克风起不来');
  has(P.vs(), '等着的');
});

it('错误说明和「插在哪」同时显示时按 Esc：只收起错误，等着的那段还在；再按一次才丢那段（验收复核 7215812098）', () => {
  const P = boot();
  P.type('A');
  P.seg(1, '等着的', { between() { P.type('B'); } });
  P.chat.voice({ seg: 2, state: 'arming', src: 'mic' });
  P.chat.voice({ seg: 2, state: 'error', title: '麦克风起不来' });
  P.key('Escape');
  ok(!P.vs().includes('麦克风起不来'), '错误收起了');
  has(P.vs(), '等着的', '那段还在');
  same(P.posted.filter((m) => m.type === 'draft').pop().pend, ['等着的'], '草稿里也还在');
  P.key('Escape');
  ok(!P.vs().includes('等着的'));
});

it('程序把选区换成一模一样的字也算改过：原来的位置作废（Codex）', () => {
  const P = boot();
  P.type('一二三');
  P.caret(1, 2);
  P.seg(1, '说的', { between() { P.caret(1, 2); P.chat.insert({ text: '二' }); } });
  eq(P.q.value, '一二三');
  has(P.vs(), '插在哪');
  ok(!P.vs().includes('插在原来的位置'));
});

it('插进来的字带 \\r\\n：先换成一个换行，后面的位置照样对（Codex）', () => {
  const P = boot();
  P.type('前后');
  P.caret(2);
  P.seg(1, '说的', { between() { P.caret(0); P.chat.insert({ text: '甲\r\n乙' }); } });
  eq(P.q.value, '甲\n乙前后');
  P.act('here0');
  eq(P.q.value, '甲\n乙前后说的');
});

T.section('聊天卡 · 取消和迟到的结果（#112 #117 回归）');

it('录音中 Esc：只丢这一段（告诉 Lua 段号），手打的字不动、不收卡；之后迟到的最终稿不进框', () => {
  const P = boot();
  P.type('我手打的草稿');
  P.chat.voice({ seg: 7, state: 'arming', src: 'mic' });
  P.chat.voice({ seg: 7, state: 'recording', src: 'mic' });
  P.key('Escape');
  same(P.mics(), [{ type: 'mic', op: 'cancel', seg: 7 }]);
  eq(P.q.value, '我手打的草稿');
  ok(!P.posted.some((m) => m.type === 'close'));
  P.chat.voice({ seg: 7, state: 'transcribing' });
  P.chat.voice({ seg: 7, state: 'final', text: '迟到的' });
  eq(P.q.value, '我手打的草稿', '迟到的不插');
  P.key('Escape');
  same(P.posted[P.posted.length - 1], { type: 'close' }, '没在录时 Esc 照旧收卡');
  eq(P.sent().length, 0);
});

it('转写中「取消」「重录」：不等结果，框里的字照常能改；迟到的最终稿不进框', () => {
  const P = boot();
  P.type('原来的');
  P.seg(3, null);
  has(P.vs(), '正在转写');
  P.type('还能打');
  eq(P.q.value, '原来的还能打');
  P.act('cancel');
  same(P.mics(), [{ type: 'mic', op: 'cancel', seg: 3 }]);
  P.chat.voice({ seg: 3, state: 'final', text: '迟到' });
  eq(P.q.value, '原来的还能打');
  P.seg(4, null);
  P.act('retry');
  has(P.vs(), '按住话筒重说');
  P.chat.voice({ seg: 4, state: 'final', text: '迟到2' });
  eq(P.q.value, '原来的还能打');
});

it('旧那段的事件晚到（新的一段已经开始）：不影响新的这段', () => {
  const P = boot();
  P.chat.voice({ seg: 1, state: 'arming', src: 'mic' });
  P.chat.voice({ seg: 2, state: 'arming', src: 'key' });
  P.chat.voice({ seg: 2, state: 'recording', src: 'key' });
  P.chat.voice({ seg: 1, state: 'error', title: '旧的错' });
  P.chat.voice({ seg: 1, state: 'final', text: '旧的字' });
  has(P.vs(), '正在收音');
  ok(!P.vs().includes('旧的错'));
  P.chat.voice({ seg: 2, state: 'transcribing' });
  P.chat.voice({ seg: 2, state: 'final', text: '新的字' });
  eq(P.q.value, '新的字');
});

it('⌘W / 宿主收卡：结束还在收音的那段，框里的字留着；已经在转写的照样转完插进来（草稿报给 Lua）', () => {
  const P = boot();
  P.type('手打');
  P.chat.voice({ seg: 1, state: 'arming', src: 'mic' });
  P.chat.voice({ seg: 1, state: 'recording', src: 'mic' });
  P.key('w', { metaKey: true });
  same(P.posted[P.posted.length - 1], { type: 'close' });
  eq(P.q.value, '手打');
  P.chat.voice({ seg: 1, state: 'final', text: '不该进来' });
  eq(P.q.value, '手打');
  P.seg(2, null);
  P.chat.closing();
  P.chat.voice({ seg: 2, state: 'final', text: '转完的' });
  eq(P.q.value, '手打转完的');
  same(P.posted.filter((m) => m.type === 'draft').pop(), { type: 'draft', text: '手打转完的', pend: [] });
  eq(P.sent().length, 0);
});

T.section('聊天卡 · 话筒和状态说明（验收 2）');

it('点话筒焦点留在输入框（mousedown 不挪焦点）；转写插进来后光标回到框里，⌘↩ / ⌘Z 照常', () => {
  const P = boot();
  const md = { button: 0, prevented: false, preventDefault() { this.prevented = true; } };
  P.fire(P.$('mic'), 'mousedown', md);
  ok(md.prevented);
  const before = P.q.focused || 0;
  P.seg(1, '说的字');
  ok((P.q.focused || 0) > before, '插完把焦点放回输入框');
});

it('话筒：按下、松开各报一次；鼠标移出按钮再松开也算松开', () => {
  const P = boot();
  const e = { button: 0, pointerId: 1, prevented: false, preventDefault() { this.prevented = true; } };
  P.fire(P.$('mic'), 'pointerdown', e);
  ok(e.prevented, '焦点留在输入框');
  (P.docOn.pointerup || []).forEach((f) => f({}));   // 在按钮外面松开
  (P.docOn.mouseup || []).forEach((f) => f({}));
  P.fire(P.$('mic'), 'pointerup', {});
  same(P.mics(), [{ type: 'mic', op: 'down' }, { type: 'mic', op: 'up' }]);
});

it('单击话筒：只提示「按住说话」，不录不发', () => {
  const P = boot();
  P.chat.voice({ seg: 1, state: 'arming', src: 'mic' });
  P.chat.voice({ seg: 1, state: 'hint', text: '按住说话' });
  has(P.vs(), '按住说话');
  P.pass(2000);
  eq(P.vs(), '', '提示一会儿就收');
  eq(P.sent().length, 0);
});

it('转写中又按话筒：Lua 回的提示不带段号，那段照样转完插进来', () => {
  const P = boot();
  P.seg(5, null);
  P.chat.voice({ state: 'hint', text: '上一段还在转写' });
  has(P.vs(), '正在转写');
  P.chat.voice({ seg: 5, state: 'final', text: '照样插' });
  eq(P.q.value, '照样插');
});

it('出错给具体原因，缺本机环境指向设置（不在聊天里下载）；打字照常；Esc 先收起说明', () => {
  const P = boot();
  P.type('先打的');
  P.seg(1, null);
  P.chat.voice({ seg: 1, state: 'error', title: '本机语音环境缺失', why: '到 夏目设置 → 语音口令 看原因', settings: true });
  has(P.vs(), '本机语音环境缺失');
  has(P.vs(), '打开夏目设置');
  ok(!/下载/.test(P.vs()), '聊天里不给下载');
  P.act('settings');
  same(P.posted[P.posted.length - 1], { type: 'openSettings' });
  P.type('接着打');
  eq(P.q.value, '先打的接着打');
  P.key('Escape');
  eq(P.vs(), '');
  ok(!P.posted.some((m) => m.type === 'close'));
  P.chat.voice({ state: 'error', title: '麦克风被占用', why: '麦克风正给「按键」用' });
  has(P.vs(), '麦克风被占用', '按下就开不了麦（没有段号）也显示');
});

T.section('聊天卡 · 草稿、开卡带的那句、提醒按钮');

it('草稿：打字、插入、发送后都报给 Lua；重开时放回存着的草稿（框里有字就不动）', () => {
  const P = boot();
  P.chat.setDraft('上次没发的');
  eq(P.q.value, '上次没发的');
  P.chat.setDraft('别的');
  eq(P.q.value, '上次没发的', '有字不覆盖');
  P.type('，接着');
  same(P.posted.filter((m) => m.type === 'draft').pop(), { type: 'draft', text: '上次没发的，接着', pend: [] });
  P.key('Enter', { metaKey: true });
  same(P.posted.filter((m) => m.type === 'draft').pop(), { type: 'draft', text: '', pend: [] });
});

it('叫夏目说的、开卡带的那句：插到光标处，能撤销，不发', () => {
  const P = boot();
  P.type('前后');
  P.caret(1);
  P.chat.insert({ text: '中' });
  eq(P.q.value, '前中后');
  eq(P.sent().length, 0);
  P.act('undo');
  eq(P.q.value, '前后');
});

it('提醒在等确认：卡上有「加上 / 不要」按钮；空着 ⌘↩ 也是加上，Esc 是不要', () => {
  const P = boot();
  P.chat.render({ title: '09:00', pending: true, rows: [{ who: 'remind', state: 'ask', zh: '加提醒：交报告 · 明天 9:00 · 工作' }] });
  has(P.$('log').innerHTML, 'data-remind="yes"');
  has(P.$('log').innerHTML, 'data-remind="no"');
  const btn = { dataset: { remind: 'no' }, disabled: false };
  P.fire(P.$('log'), 'click', { target: { closest: (sel) => (sel === 'button[data-remind]' ? btn : null) }, preventDefault() {} });
  same(P.posted.pop(), { type: 'remind', yes: false });
  P.key('Enter', { metaKey: true });
  same(P.posted.pop(), { type: 'remind', yes: true });
  P.key('Escape');
  same(P.posted.pop(), { type: 'remind', yes: false });
});

it('卡片窗口失去焦点：还按着话筒就算松开，并告诉 Lua（右 ⌥ 不再当卡里的按住说）', () => {
  const P = boot();
  P.fire(P.$('mic'), 'pointerdown', { button: 0, preventDefault() {} });
  (P.winOn.blur || []).forEach((f) => f({}));
  same(P.posted.slice(-2), [{ type: 'mic', op: 'up' }, { type: 'focus', on: false }]);
  (P.winOn.focus || []).forEach((f) => f({}));
  same(P.posted[P.posted.length - 1], { type: 'focus', on: true });
});


T.section('聊天卡 · 识别建议（PRO-693）');

// 替 Lua 发这段的建议（chatvoice.lua 在 final 之后才发）
const fix = (P, n, list) => P.chat.voice({ seg: n, state: 'fix', fixes: list });
const KH = [{ from: '开护', to: '开户', nth: 1 }];

it('验收 1、2：原稿马上进框、能发，不等建议；建议到了不改字，只出提示行', () => {
  const P = boot();
  P.seg(1, '我想去银行开护');
  eq(P.q.value, '我想去银行开护', '原稿马上插进框');
  ok(!P.vs().includes('可能是'), '还没有建议就不提');
  fix(P, 1, KH);
  eq(P.q.value, '我想去银行开护', '建议到了也不改字');
  has(P.vs(), '可能是：<em>开护</em> → <em>开户</em>');
  has(P.vs(), 'data-act="fix" data-i="0">换上');
  has(P.vs(), '撤销这段', '「撤销这段」照样在');
  eq(P.sent().length, 0, '不发');
  P.key('Enter', { metaKey: true });
  same(P.sent(), [{ type: 'send', text: '我想去银行开护' }], '没换就照原稿发');
});

it('验收 2：点「换上」才换；换完写「已换成」、能撤销，撤销后又是「换上」；草稿跟着存', () => {
  const P = boot();
  P.seg(1, '我想去银行开护');
  fix(P, 1, KH);
  P.act('fix', 0);
  eq(P.q.value, '我想去银行开户');
  has(P.vs(), '已换成「<em>开户</em>」');
  has(P.vs(), 'data-act="unfix" data-i="0">撤销');
  ok(!P.vs().includes('可能是'), '换上了就不再写「可能是」');
  same(P.posted.filter((m) => m.type === 'draft').pop(), { type: 'draft', text: '我想去银行开户', pend: [] });
  eq(P.q.selectionStart, 7, '光标在换上的词后面');
  P.act('unfix', 0);
  eq(P.q.value, '我想去银行开护');
  has(P.vs(), '可能是：<em>开护</em> → <em>开户</em>');
  P.act('fix', 0);
  eq(P.q.value, '我想去银行开户', '撤销后还能再换上');
  P.key('Enter', { metaKey: true });
  same(P.sent(), [{ type: 'send', text: '我想去银行开户' }]);
  ok(!P.vs().includes('已换成'), '发出去就收起');
});

it('验收 3：手改、改回原样、已发送、又录了一段、撤销这段、收了卡：之后晚到的建议不显示，字不变', () => {
  const cases = {
    手改: (P) => P.type('吧'),
    改回原样: (P) => { P.type('吧'); P.q.value = '我想去银行开护'; P.caret(7); P.fire(P.q, 'input', {}); },
    输入了一样的字: (P) => P.fire(P.q, 'input', {}),
    已发送: (P) => P.key('Enter', { metaKey: true }),
    又录了一段: (P) => { P.chat.voice({ seg: 2, state: 'arming', src: 'mic' }); P.chat.voice({ seg: 2, state: 'recording', src: 'mic' }); },
    撤销这段: (P) => P.act('undo'),
    收了卡: (P) => P.chat.closing(),
    叫夏目说的插进来: (P) => P.chat.insert({ text: '谢谢' }),
  };
  for (const [name, cause] of Object.entries(cases)) {
    const P = boot();
    P.seg(1, '我想去银行开护');
    cause(P);
    const before = P.q.value;
    fix(P, 1, KH);
    ok(!P.vs().includes('可能是'), name + '：晚到的建议不该显示');
    eq(P.q.value, before, name + '：字不该变');
  }
});

it('验收 3：建议已经显示着，再手改、发送、又录一段、撤销这段、收卡：提示行马上收起', () => {
  const cases = {
    手改: (P) => P.type('吧'),
    已发送: (P) => P.key('Enter', { metaKey: true }),
    又录了一段: (P) => { P.chat.voice({ seg: 2, state: 'arming', src: 'mic' }); P.chat.voice({ seg: 2, state: 'recording', src: 'mic' }); },
    撤销这段: (P) => P.act('undo'),
    收了卡: (P) => P.chat.closing(),
  };
  for (const [name, cause] of Object.entries(cases)) {
    const P = boot();
    P.seg(1, '我想去银行开护');
    fix(P, 1, KH);
    has(P.vs(), '可能是', name);
    cause(P);
    ok(!P.vs().includes('可能是') && !P.vs().includes('换上'), name + '：该收起');
  }
});

it('只按了一下话筒（没真开始收音）不算又录了一段：建议照样显示', () => {
  const P = boot();
  P.seg(1, '我想去银行开护');
  P.chat.voice({ seg: 2, state: 'arming', src: 'mic' });
  P.chat.voice({ seg: 2, state: 'hint', text: '按住说话' });
  fix(P, 1, KH);
  has(P.vs(), '可能是');
});

it('换上以后又手改：建议和「撤销」都收起，晚到的不再出现', () => {
  const P = boot();
  P.seg(1, '我想去银行开护');
  fix(P, 1, KH);
  P.act('fix', 0);
  P.type('啊');
  ok(!P.vs().includes('已换成') && !P.vs().includes('unfix'), '收起');
  P.act('unfix', 0);
  eq(P.q.value, '我想去银行开户啊', '收起后点不了');
});

it('不是这段的建议、一段第二次来的、空的：都不理', () => {
  const P = boot();
  P.seg(3, '我想去银行开护');
  fix(P, 2, KH);
  ok(!P.vs().includes('可能是'), '段号对不上');
  fix(P, 3, []);
  ok(!P.vs().includes('可能是'), '空的');
  fix(P, 3, KH);
  ok(!P.vs().includes('可能是'), '空的那次已经算这段的结果了');
  const Q = boot();
  Q.seg(4, '我想去银行开护');
  fix(Q, 4, KH);
  fix(Q, 4, [{ from: '银行', to: '很行', nth: 1 }]);
  ok(!Q.vs().includes('很行'), '一段只收一次');
});

it('验收 4：只在这段插进去的范围里换，框里别处一样的字不动（前面、后面都有）', () => {
  const P = boot();
  P.type('先开护，后');
  P.caret(4);
  P.seg(1, '再开护');
  eq(P.q.value, '先开护，再开护后');
  fix(P, 1, KH);
  P.act('fix', 0);
  eq(P.q.value, '先开护，再开户后', '换的是这段里的，不是框里第一个');
  P.act('unfix', 0);
  eq(P.q.value, '先开护，再开护后');
});

it('验收 4：nth = 第几处（不重叠）；找不到、和别的重叠的不要；最多 3 条', () => {
  const P = boot();
  P.seg(1, '开护还是开护');
  fix(P, 1, [{ from: '开护', to: '开户', nth: 2 }]);
  P.act('fix', 0);
  eq(P.q.value, '开护还是开户');
  const Q = boot();
  Q.seg(1, '甲乙丙丁戊己');
  fix(Q, 1, [{ from: '甲', to: 'A', nth: 2 }, { from: '乙丙', to: 'B', nth: 1 }, { from: '丙丁', to: 'C', nth: 1 }, { from: '丁', to: 'D', nth: 1 },
    { from: '戊', to: 'E', nth: 1 }, { from: '己', to: 'F', nth: 1 }, { from: '戊', to: '戊', nth: 1 }]);
  const v = Q.vs();
  ok(!v.includes('<em>A</em>'), '第 2 处没有');
  ok(!v.includes('<em>C</em>'), '和「乙丙」重叠');
  ok(v.includes('<em>B</em>') && v.includes('<em>D</em>') && v.includes('<em>E</em>'), '留下的三条');
  ok(!v.includes('<em>F</em>'), '最多 3 条');
  eq((v.match(/data-act="fix"/g) || []).length, 3);
});

it('验收 4：换了一条，别的建议的位置跟着挪；换的顺序随便', () => {
  const P = boot();
  P.seg(1, '我想开护去银航');
  fix(P, 1, [{ from: '开护', to: '开个户', nth: 1 }, { from: '银航', to: '银行', nth: 1 }]);
  P.act('fix', 0);
  eq(P.q.value, '我想开个户去银航');
  P.act('fix', 1);
  eq(P.q.value, '我想开个户去银行');
  P.act('unfix', 0);
  eq(P.q.value, '我想开护去银行');
  P.act('unfix', 1);
  eq(P.q.value, '我想开护去银航');
});

it('验收 4：英文前后补了空格的那段，位置按补完的算', () => {
  const P = boot();
  P.type('hello');
  P.seg(1, 'wrold ok');
  eq(P.q.value, 'hello wrold ok', '前面补了一个空格');
  fix(P, 1, [{ from: 'wrold', to: 'world', nth: 1 }]);
  P.act('fix', 0);
  eq(P.q.value, 'hello world ok');
});

it('验收 5：转写回来时框里改过、等你挑插在哪的那段，不给建议（挑完插进去也不给）', () => {
  const P = boot();
  P.seg(1, '我想去银行开护', { between: () => P.type('嗯') });
  has(P.vs(), '插在哪');
  fix(P, 1, KH);
  ok(!P.vs().includes('可能是'), '等着挑的时候不给');
  P.act('here');
  has(P.q.value, '开护');
  fix(P, 1, KH);
  ok(!P.vs().includes('可能是'), '挑完插进去也不给');
});

it('收卡时还在转写的那段：转完照样插进框里，但不再等它的建议', () => {
  const P = boot();
  P.chat.voice({ seg: 1, state: 'arming', src: 'mic' });
  P.chat.voice({ seg: 1, state: 'recording', src: 'mic' });
  P.chat.voice({ seg: 1, state: 'transcribing' });
  P.chat.closing();
  P.chat.voice({ seg: 1, state: 'final', text: '我想去银行开护' });
  eq(P.q.value, '我想去银行开护', '原稿照样进框');
  fix(P, 1, KH);
  ok(!P.vs().includes('可能是'), '不给建议');
});

it('换上以后：⌘Z 先撤最后换上的词，再按才撤整段；「撤销这段」连换上的词一起撤掉', () => {
  const P = boot();
  P.type('前面');
  P.seg(1, '开护和银航');
  fix(P, 1, [{ from: '开护', to: '开户', nth: 1 }, { from: '银航', to: '银行', nth: 1 }]);
  P.act('fix', 1);
  P.act('fix', 0);
  eq(P.q.value, '前面开户和银行');
  ok(P.key('z', { metaKey: true }).prevented, '⌘Z 由卡片处理');
  eq(P.q.value, '前面开护和银行', '先撤最后换上的');
  P.key('z', { metaKey: true });
  eq(P.q.value, '前面开护和银航');
  P.key('z', { metaKey: true });
  eq(P.q.value, '前面', '再按撤掉整段');
  const Q = boot();
  Q.seg(1, '我想去银行开护');
  fix(Q, 1, KH);
  Q.act('fix', 0);
  has(Q.vs(), '撤销这段');
  Q.act('undo');
  eq(Q.q.value, '', '整段连换上的词一起撤掉');
  ok(!Q.vs().includes('已换成'), '建议收起');
});

// 黑盒 c90ca866 第 6 条：建议到了，状态行从「说完了」一行变成两行，输入框被顶上去 20 点（卡底下的发送不动、上面的框往上长）。
// 假 DOM 量不了高度，这里验结构：只有一条建议时，建议顶替「说完了」那一行（和「撤销这段」同排），不另起一行
it('黑盒第 6 条：建议到了不多出一行：顶替「说完了」那句，和「撤销这段」同排；换上以后也一样', () => {
  const css = html.slice(html.indexOf('<style>'), html.indexOf('</style>'));
  const rule = (sel) => { const m = new RegExp(sel.replace(/[.*]/g, '\\$&') + '\\{([^}]*)\\}').exec(css); return m ? m[1] : ''; };
  ok(rule('.vs .fx') !== '', '有 .vs .fx 的样式');
  ok(!/flex-basis:\s*100%/.test(rule('.vs .fx')), '建议那条不占一整行（占整行就会把状态行撑成两行）');
  const P = boot();
  P.seg(1, '我想去银行开护');
  has(P.vs(), '说完了');
  fix(P, 1, KH);
  ok(!P.vs().includes('说完了'), '建议顶替「说完了」那句');
  has(P.vs(), '可能是：<em>开护</em> → <em>开户</em>');
  has(P.vs(), '撤销这段');
  ok(!/class="(pv|why)"/.test(P.vs()), '没有别的占整行的块');
  P.act('fix', 0);
  ok(!P.vs().includes('说完了'), '换上以后也不回来');
  has(P.vs(), '已换成「<em>开户</em>」');
  has(P.vs(), '撤销这段');
});

T.done();

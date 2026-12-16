// 答案卡网页（plugins/natsume-ask/ask.html）· 能对话（11-12 用户：答案卡改成能对话）。node 跑，很小的假 DOM。
// 认出的那句放在底下输入行里能改（draftSeq 变了才换，重画不冲掉正在改的）；追问时确认那一步也看得到认出的字（以前只写「还没发」）；
// 输入行的 ↩ / Esc 发给 Lua；中文输入法选字时的回车不算。
'use strict';
const fs = require('fs');
const path = require('path');
const vm = require('vm');
const T = require('../../test/framework.js');
const { it, eq, same, ok, has } = T;

const html = fs.readFileSync(path.join(__dirname, 'ask.html'), 'utf8');
const src = html.slice(html.lastIndexOf('<script>') + 8, html.lastIndexOf('</script>'));
const mdSrc = fs.readFileSync(path.join(__dirname, '../natsume-chat/md.js'), 'utf8');

function boot() {
  const els = {}, posted = [];
  const el = (id) => ({ id, innerHTML: '', value: '', hidden: false, readOnly: false, placeholder: '', className: '', style: {}, on: {},
    selectionStart: 0, selectionEnd: 0, focused: false,
    addEventListener(t, f) { (this.on[t] = this.on[t] || []).push(f); }, focus() { this.focused = true; }, setSelectionRange() {},
    querySelector() { return { scrollTop: 0, scrollHeight: 0, addEventListener() {} }; }, getBoundingClientRect() { return { width: 480, height: 300 }; } });
  const document = { getElementById: (id) => els[id] || (els[id] = el(id)), addEventListener() {} };
  const sandbox = { window: {}, document, console, webkit: { messageHandlers: { ask: { postMessage: (m) => posted.push(JSON.parse(JSON.stringify(m))) } } } };
  sandbox.globalThis = sandbox;
  vm.createContext(sandbox);
  vm.runInContext(mdSrc, sandbox, { filename: 'md.js' });
  vm.runInContext(src, sandbox, { filename: 'ask.html' });
  const g = (id) => document.getElementById(id);
  const key = (k, extra) => { const ev = Object.assign({ key: k, isComposing: false, keyCode: 0, metaKey: false, altKey: false, ctrlKey: false, shiftKey: false, preventDefault() {} }, extra || {});
    (g('q').on.keydown || []).forEach((f) => f(ev)); };
  // 点卡片上的东西（页面把点击挂在 #card 上，按 data-act 认按钮）：act 给 null 就是点在别处
  const click = (act) => { const target = { closest: (sel) => (sel === '[data-act]' && act ? { getAttribute: (a) => (a === 'data-act' ? act : null) } : null) };
    (g('card').on.click || []).forEach((f) => f({ target, preventDefault() {} })); };
  return { ask: sandbox.window.ask, view: g('view'), q: g('q'), inp: g('in'), ftw: g('ftw'), card: g('card'), posted, key, click };
}
const S = (o) => Object.assign({ mode: 'answer', app: 'Example Terminal', turns: [], draft: '', draftSeq: 0 }, o);

T.section('答案卡 · 输入行');

it('确认：认出的那句放进输入行（不在上面重复画），写「能直接改」；页脚 ↩ 发出', () => {
  const P = boot();
  P.ask.render(S({ phase: 'confirm', turns: [{ q: '我明天就要去中国了' }], draft: '我明天就要去中国了', draftSeq: 1 }));
  eq(P.q.value, '我明天就要去中国了');
  ok(P.q.focused, '交给输入行');
  ok(!P.view.innerHTML.includes('我明天就要去中国了'), '上面不重复');
  has(P.view.innerHTML, '能直接改');
  has(P.ftw.innerHTML, '发出');
});

it('追问时的确认（以前只写「还没发」，看不到认出的字）：前面几轮照画，认出的这句在输入行里', () => {
  const P = boot();
  P.ask.render(S({ phase: 'confirm', turns: [{ q: '我明天就要去中国了', text: '一路顺风' }, { q: '我想再买巧克力' }], draft: '我想再买巧克力', draftSeq: 3 }));
  has(P.view.innerHTML, '我明天就要去中国了'); has(P.view.innerHTML, '一路顺风');
  eq(P.q.value, '我想再买巧克力');
  has(P.view.innerHTML, '能直接改');
});

it('重画不冲掉正在改的：draftSeq 没变就不换输入行里的字', () => {
  const P = boot();
  const s = S({ phase: 'confirm', turns: [{ q: '原来' }], draft: '原来', draftSeq: 5 });
  P.ask.render(s);
  P.q.value = '改过的';
  P.ask.render(S({ phase: 'confirm', turns: [{ q: '原来' }], draft: '原来', draftSeq: 5 }));
  eq(P.q.value, '改过的');
});

it('输入行 ↩ 带着字发给 Lua；输入法选字时的回车不算；Esc / ⌘W 发 esc', () => {
  const P = boot();
  P.ask.render(S({ phase: 'done', turns: [{ q: '饿', text: '吃点东西' }], draftSeq: 1 }));
  P.q.value = '吃什么好';
  P.key('Enter', { isComposing: true });
  eq(P.posted.filter((m) => m.type === 'enter').length, 0, '选字的回车不算');
  P.key('Enter');
  same(P.posted.filter((m) => m.type === 'enter'), [{ type: 'enter', text: '吃什么好' }]);
  P.key('Escape'); P.key('w', { metaKey: true });
  eq(P.posted.filter((m) => m.type === 'esc').length, 2);
});

it('答完：输入行空着时页脚写原来的 ↩（复制 / 贴上……），打了字改写「发」', () => {
  const P = boot();
  const s = S({ phase: 'done', turns: [{ q: '饿', text: '吃点东西' }], draftSeq: 2, enter: '复制' });
  P.ask.render(s);
  has(P.ftw.innerHTML, '复制');
  P.q.value = '还有呢';
  (P.q.on.input || []).forEach((f) => f({}));
  has(P.ftw.innerHTML, '<b>↩</b>发');
});

it('回答断在半路（出错，但已经收到一段正文）：正文留着，下面一行「回答断在半路了」；多轮时也一样（#156 验收 9.5）', () => {
  const P = boot();
  P.ask.render(S({ phase: 'error', turns: [{ q: '讲讲', text: '问大模型的已收部分。' }],
    error: { title: '回答断在半路了。', why: '上面是收到的部分，回车重试。' } }));
  has(P.view.innerHTML, '问大模型的已收部分。');
  has(P.view.innerHTML, '回答断在半路了');
  ok(P.view.innerHTML.indexOf('问大模型的已收部分。') < P.view.innerHTML.indexOf('回答断在半路了'), '提示在正文下面');
  P.ask.render(S({ phase: 'error', turns: [{ q: '第一问', text: '第一答' }, { q: '第二问', text: '第二答收到一半' }],
    error: { title: '回答断在半路了。', why: '上面是收到的部分，回车重试。' } }));
  has(P.view.innerHTML, '第二答收到一半');
  has(P.view.innerHTML, '回答断在半路了');
  P.ask.render(S({ phase: 'error', turns: [{ q: '讲讲', text: '' }], error: { title: '连不上 DeepSeek。', why: '看看网络' } }));
  has(P.view.innerHTML, '连不上 DeepSeek');
});

it('在听、在想时输入行只读；待办列表那张卡没有输入行', () => {
  const P = boot();
  P.ask.render(S({ phase: 'thinking', turns: [{ q: '问' }], draftSeq: 1 }));
  ok(P.q.readOnly);
  P.ask.render(S({ phase: 'done', mode: 'list', items: [], draftSeq: 2 }));
  ok(P.inp.hidden);
});

T.section('答案卡 · 缺 / 错密钥（#299）');

it('#299 缺密钥：出错那块带「配置密钥」按钮，不出命令行命令；点按钮只发 promptKey（不带服务名），点别处不发', () => {
  const P = boot();
  P.ask.render(S({ phase: 'error', turns: [{ q: '问', text: '' }],
    error: { title: '钥匙串里没有 DeepSeek 密钥。', why: '点「配置密钥」存进这台 Mac 的钥匙串，存好后回车重试。', key: '配置密钥' } }));
  has(P.view.innerHTML, 'data-act="promptKey"');
  has(P.view.innerHTML, '>配置密钥</button>');
  ok(!/security|add-generic-password|命令行/.test(P.view.innerHTML), '不出命令行命令');
  ok((P.card.on.click || []).length > 0, '卡片上接着点击');
  P.click(null);
  eq(P.posted.filter((m) => m.type === 'promptKey').length, 0, '点在别处不发');
  P.click('promptKey');
  same(P.posted.filter((m) => m.type === 'promptKey'), [{ type: 'promptKey' }]);
});

it('#299 密钥被拒（追问到第二轮）：按钮写「更换密钥」；别的错没有按钮', () => {
  const P = boot();
  P.ask.render(S({ phase: 'error', turns: [{ q: '一', text: '答一' }, { q: '二', text: '' }],
    error: { title: 'DeepSeek 不认这把密钥。', why: '密钥可能失效了，点「更换密钥」换一把，存好后回车重试。', key: '更换密钥' } }));
  has(P.view.innerHTML, '>更换密钥</button>');
  P.ask.render(S({ phase: 'error', turns: [{ q: '问', text: '' }], error: { title: '连不上 DeepSeek。', why: '看看网络' } }));
  ok(!P.view.innerHTML.includes('data-act="promptKey"'), '连不上不给密钥按钮');
});

it('#299 存好了：那块换成墨绿的「存好了」、没有按钮；没存上：原提示和按钮留着，下面一行原因（转义）', () => {
  const P = boot();
  P.ask.render(S({ phase: 'error', turns: [{ q: '问', text: '' }], error: { title: '存好了。', why: '回车再问一次试试。', ok: true } }));
  has(P.view.innerHTML, 'class="err ok"');
  has(P.view.innerHTML, '回车再问一次试试');
  ok(!P.view.innerHTML.includes('data-act="promptKey"'), '存好了不再给按钮');
  has(P.ftw.innerHTML, '重试', '↩ 还是重试');
  P.ask.render(S({ phase: 'error', turns: [{ q: '问', text: '' }],
    error: { title: 'DeepSeek 不认这把密钥。', why: '换一把', key: '更换密钥', note: '没存上：<b>框里是空的</b>。' } }));
  has(P.view.innerHTML, 'DeepSeek 不认这把密钥。');
  has(P.view.innerHTML, '>更换密钥</button>');
  has(P.view.innerHTML, '没存上：&lt;b&gt;框里是空的&lt;/b&gt;。');
});

T.section('答案卡 · NatsumeAIRI 问话桥（PRO-855）');

it('那条路出错：带「关掉桥接」按钮，点了只发 airiOff；别的错没有这个按钮', () => {
  const P = boot();
  P.ask.render(S({ phase: 'error', app: 'NatsumeAIRI', turns: [{ q: '问', text: '' }],
    error: { title: '连不上 NatsumeAIRI。', why: '打开它再回车重试。', button: '关掉桥接' } }));
  has(P.view.innerHTML, '>关掉桥接</button>');
  has(P.ftw.innerHTML, '重试');
  P.ask.render(S({ phase: 'done', turns: [{ q: '问', text: '答' }], by: 'NATSUMEAIRI', time: '1.2s' }));
  has(P.ftw.innerHTML, 'NATSUMEAIRI'); has(P.ftw.innerHTML, '1.2s');
  ok(!P.ftw.innerHTML.includes('DEEPSEEK'), '页脚不写错来源');
  P.ask.render(S({ phase: 'error', app: 'NatsumeAIRI', turns: [{ q: '问', text: '' }],
    error: { title: '连不上 NatsumeAIRI。', why: '打开它再回车重试。', button: '关掉桥接' } }));
  P.click('airiOff');
  same(P.posted.filter((m) => m.type === 'airiOff'), [{ type: 'airiOff' }]);
  P.ask.render(S({ phase: 'error', turns: [{ q: '问', text: '' }], error: { title: '连不上 DeepSeek。', why: '看看网络' } }));
  ok(!P.view.innerHTML.includes('data-act="airiOff"'), '别的错没有');
});

T.done();

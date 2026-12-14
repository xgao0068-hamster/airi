// 设置面板网页的冒烟测试（plugins/natsume-settings/settings.html，11-07 架构检查补的）。node 跑，不用网页应用。
// 起因：5bec777 几个会话各自只提交自己那几段、拼错了位置，右键菜单的「上移 / 下移 / 删 / 回到出厂」被包进「全部忘掉」的判断里，
// 按了没反应，没有测试所以没人发现。这里拿一份去掉了个人内容的真状态（test-state.json，11-07 从本机面板导出），
//   1 每一页都画得出来、不报错；
//   2 页面上每个 data-key 都是 Lua 声明过的键（拼错了键名、插件改了名就报）；
//   3 点按钮、改框发给 Lua 的消息对（快捷轮盘的点、改、挪、删、拖，开关按类型换值、「更多」那页按声明画）。
// 用一个很小的假 DOM：只记 innerHTML、事件回调和发出去的消息；点击用造好的 target 交给页面挂的回调。
'use strict';
const fs = require('fs');
const path = require('path');
const vm = require('vm');
const T = require('../../test/framework.js');
const { it, eq, same, has, ok } = T;

const html = fs.readFileSync(path.join(__dirname, 'settings.html'), 'utf8');
const src = html.slice(html.lastIndexOf('<script>') + 8, html.lastIndexOf('</script>'));
const STATE = JSON.parse(fs.readFileSync(path.join(__dirname, 'test-state.json'), 'utf8'));
// 设置目录（PRO-662）：页面认页的标识（data-page、记上次那页、搜索结果），用例照旧写页名，P.page / P.pages / P.cur 在这里换算
const DIR = JSON.parse(fs.readFileSync(path.join(__dirname, 'settings-catalog.json'), 'utf8'));
const TITLE = Object.fromEntries(DIR.page.map((p) => [p.id, p.name]));
const PAGE = Object.fromEntries(DIR.page.map((p) => [p.name, p.id]));

function classes() {
  const s = new Set();
  return { add: (c) => s.add(c), remove: (c) => s.delete(c), toggle: (c, on) => (on ? s.add(c) : s.delete(c)), contains: (c) => s.has(c) };
}
function el(id) {
  const on = {};
  return { id, innerHTML: '', scrollTop: 0, on, value: '', style: {}, hidden: false, classList: classes(), addEventListener(t, f) { (on[t] = on[t] || []).push(f); },
    querySelector() { return { focus() {} }; }, querySelectorAll() { return []; }, focus() { this.focused = true; }, blur() { this.focused = false; }, select() {}, setSelectionRange() {},
    insertAdjacentHTML(where, h) { this.innerHTML = h + this.innerHTML; } };
}
// 右边的「行」（纯键盘用）：照 innerHTML 切成 .item / tbody 里的 tr / .tools，每行认得自己里面的开关、框、按钮
function rowsOf(html, fire, main, P) {
  const starts = [];
  const re = /<div class="item[ "]|<div class="tools"|<div class="wkb"|<tr[ >]/g;   // 表格行开头可能带 data-tbl / data-row（PRO-394）
  let m;
  while ((m = re.exec(html))) if (!(m[0].startsWith('<tr') && html.slice(m.index - 7, m.index) === '<thead>')) starts.push(m.index);
  return starts.map((a, i) => {
    const h = html.slice(a, starts[i + 1] ?? html.length);
    const row = { html: h, classList: classes(), scrollIntoView() {} };
    // 属性选择器（[data-key="…"]、[data-find="…"]）：这一行里有就算；matches 只看这一行自己的开头标签
    const tag = h.slice(0, h.indexOf('>') + 1);
    row.matches = (sel) => { const a = /^\[(data-[a-z-]+)="(.+)"\]$/.exec(sel); return !!a && tag.includes(`${a[1]}="${a[2]}"`); };
    row.dataset = {};   // 开头标签上的 data-*（data-find 等）
    // 和真 DOM 一样把属性值里的转义还原（data-rec 里全是引号，页面拿它和自己手上的原文比，PRO-394）
    const unesc = (v) => v.replace(/&(amp|lt|gt|quot);/g, (_, e) => ({ amp: '&', lt: '<', gt: '>', quot: '"' })[e]);
    for (const a of tag.matchAll(/data-([a-z-]+)="([^"]*)"/g)) row.dataset[a[1].replace(/-([a-z])/g, (_, c) => c.toUpperCase())] = unesc(a[2]);
    row.querySelector = (sel) => {
      if (sel === '[data-key]') { const km = /data-key="([^"]+)"/.exec(h); return km ? { dataset: { key: km[1] } } : null; }
      const k = /^\[(data-[a-z-]+)="(.+)"\]$/.exec(sel);
      if (k) return h.includes(`${k[1]}="${k[2]}"`) ? {} : null;
      if (sel === '.nm') { const nm = /<div class="nm">([^<]*)/.exec(h); return nm ? { firstChild: { textContent: nm[1] } } : null; }
      // 「她记得的事」那条的「删」、按钮那行的第一个按钮或框（#270 重画后按它们找回高亮）
      if (sel === '[data-forget]') { const fm = /data-forget="([^"]*)" data-id="([^"]*)"/.exec(h); return fm ? { dataset: { forget: fm[1], id: fm[2] } } : null; }
      if (sel === '[data-act], [data-wact], [id]') {
        const am = /\s(data-act|data-wact|id)="([^"]*)"/.exec(h);
        return !am ? null : am[1] === 'id' ? { id: am[2], dataset: {} } : { id: '', dataset: am[1] === 'data-act' ? { act: am[2] } : { wact: am[2] } };
      }
      if (sel === '.seg') {
        const sm = /<span class="seg" data-key="([^"]+)">(.*?)<\/span>/.exec(h);
        if (!sm) return null;
        const bs = [...sm[2].matchAll(/<button data-v="([^"]*)" class="([^"]*)"/g)].map((b) => ({
          classList: { contains: (c) => b[2].split(' ').includes(c) },
          click() { const btn = { dataset: { v: b[1] }, parentElement: { dataset: { key: sm[1] } } }; fire(main, 'click', { dataset: {}, closest: (x) => (x === '.seg button' ? btn : null) }); },
        }));
        return { querySelectorAll: () => bs };
      }
      if (sel.startsWith('input.num')) {
        const nm = /<input class="num[^"]*" data-key="([^"]+)" data-min="([^"]*)" data-max="([^"]*)" value="([^"]*)"/.exec(h);
        if (!nm) return null;
        const f = { type: 'text', value: nm[4], dataset: { key: nm[1], min: nm[2], max: nm[3] }, classList: { contains: (c) => c === 'num', add() {} },
          dispatchEvent(ev) { fire(main, ev.type, f); } };
        return f;
      }
      if (sel.startsWith('input:not')) {
        // 和真 DOM 一样，没有 class 的框（表格里的 data-sc / data-la / data-preset / data-app）也算（PRO-394：␣ 在表格行上进框）
        return /<input(?![^>]*type="range")|<textarea|<select/.test(h) ? { focus() { P.focused = h; }, select() {} } : null;
      }
      // 行内提示里的按钮（PRO-663：去打开、去配密钥、保留哪边）：这一行第一个 .hint 里第一个没灰的按钮，按开头标签上的 data-* 点
      if (sel === '.hint button.btn:not([disabled])') {
        const hm = /<div class="hint">([\s\S]*?)<\/div>/.exec(h);
        const bm = hm && /<button class="btn"((?:\s+data-[a-z-]+="[^"]*")+)>/.exec(hm[1]);
        if (!bm) return null;
        const dataset = {};
        for (const a of bm[1].matchAll(/data-([a-z-]+)="([^"]*)"/g)) dataset[a[1].replace(/-([a-z])/g, (_, c) => c.toUpperCase())] = unesc(a[2]);
        return { click() { fire(main, 'click', { dataset, closest: () => null }); } };
      }
      if (sel.startsWith('button')) {
        const bm = /<button class="btn" data-(act|fix)="([^"]+)"(?! disabled)/.exec(h);
        return bm ? { click() { fire(main, 'click', { dataset: { [bm[1]]: bm[2] }, closest: () => null }); } } : null;
      }
      return null;
    };
    return row;
  });
}
function boot() {
  const els = {}, posted = [], docOn = {};
  const document = {
    getElementById: (id) => els[id] || (els[id] = el(id)),
    addEventListener(t, f) { (docOn[t] = docOn[t] || []).push(f); },
    activeElement: null, querySelector: () => null,
    // <template>：只够 customRows 用（11-12 搜索搜单独画的行）：切出 .item 和带 data-find 的块（快捷轮盘那块），
    // 认得 .nm 的名字、整行的字、开头标签上的 class 和 data-*、行里第一个 data-key
    createElement() {
      const t = { content: { querySelectorAll() {
        const parts = t.innerHTML.split(/(?=<div class="(?:item|wkb)[ "])/).filter((x) => /^<div class="item/.test(x) || /^<div class="wkb"[^>]*data-find=/.test(x));
        return parts.map((h) => { const nm = /<div class="nm">([^<]*)/.exec(h);
          const tag = h.slice(0, h.indexOf('>') + 1), cls = (/class="([^"]*)"/.exec(tag) || [])[1] || '';
          const dataset = {};
          for (const a of tag.matchAll(/data-([a-z-]+)="([^"]*)"/g)) dataset[a[1].replace(/-([a-z])/g, (_, c) => c.toUpperCase())] = a[2];
          const key = /data-key="([^"]+)"/.exec(h);
          return { textContent: h.replace(/<[^>]+>/g, ''), dataset, classList: { contains: (c) => cls.split(' ').includes(c) },
            querySelector: (sel) => (sel === '.nm' ? (nm ? { firstChild: { textContent: nm[1] } } : null)
              : sel === '[data-key]' ? (key ? { dataset: { key: key[1] } } : null) : null) }; });
      } }, innerHTML: '' };
      return t;
    },
    querySelectorAll(sel) {
      if (sel === '#side a[data-page]') return [...document.getElementById('navlist').innerHTML.matchAll(/data-page="([^"]+)"/g)].map((x) => ({ dataset: { page: x[1] } }));
      return [];
    },
  };
  class Event { constructor(type) { this.type = type; } }
  // 页面排的定时器不自己跑：记下来，用例里 P.timers.splice(0).forEach((f) => f()) 手动触发（PRO-436：「全部忘掉」4 秒后复原那次重画）
  const timers = [], delays = [];   // delays：每个定时器排的是多少毫秒
  // 下一帧（requestAnimationFrame）同样不自己跑：P.frames.splice(0).forEach((f) => f()) 当作画下一帧（PRO-452）
  const frames = [];
  const sandbox = { window: {}, document, Event, console: { log() {} }, setTimeout(f, ms) { timers.push(f); delays.push(ms); return timers.length; }, CSS: { escape: (s) => s },
    requestAnimationFrame(f) { frames.push(f); return frames.length; },
    webkit: { messageHandlers: { settings: { postMessage: (m) => posted.push(JSON.parse(JSON.stringify(m))) } } } };
  sandbox.globalThis = sandbox;
  vm.createContext(sandbox);
  const fire = (node, type, target) => (node.on[type] || []).forEach((f) => f({ target, preventDefault() {} }));
  const P = { viewH: 1e9 };
  // 右边的行：选着的 .kb 记在行上。和真 DOM 一样，每给 innerHTML 赋一次值就换一批新的行（哪怕字一样），旧行上的 .kb 跟着没了
  // （PRO-436：以前按字一样不一样缓存，页面自己重画出一样的字时 .kb 还留着，测不出「重画后高亮没了」）
  const main = document.getElementById('main');
  // 快捷轮盘的 svg：摆在页面左上角、300 宽（和 viewBox 一样），拖的坐标就是轮盘坐标
  document.getElementById('mwheel').getBoundingClientRect = () => ({ left: 0, top: 0, width: 300, height: 300 });
  let mainHtml = main.innerHTML, cache = null;
  main.getBoundingClientRect = () => ({ top: 0, bottom: P.viewH });
  Object.defineProperty(main, 'innerHTML', { get: () => mainHtml, set(h) { mainHtml = h; cache = null; } });
  main.querySelectorAll = (sel) => {
    if (!cache) {
      cache = rowsOf(mainHtml, fire, main, P);
      // 版面（PRO-436 黑盒退回：长表里「加一条」把选着的行挤出视口）：每行 10 高、从上往下排；右边那块高 P.viewH（默认很大，全都看得见），
      // 滚到哪儿记在 main.scrollTop；scrollIntoView 照 block: 'nearest'，挪到这一行刚好整行看得见
      cache.forEach((r, i) => {
        r.getBoundingClientRect = () => ({ top: i * 10 - main.scrollTop, bottom: i * 10 + 10 - main.scrollTop });
        r.scrollIntoView = () => { const a = r.getBoundingClientRect(); main.scrollTop += a.top < 0 ? a.top : a.bottom > P.viewH ? a.bottom - P.viewH : 0; };
      });
    }
    return sel === '.kb' ? cache.filter((r) => r.classList.contains('kb')) : cache;
  };
  vm.runInContext(src, sandbox, { filename: 'settings.html' });
  const side = els.side, nav = document.getElementById('navlist'), kbq = document.getElementById('kbq'), kbres = document.getElementById('kbres');
  return Object.assign(P, {
    posted, timers, delays, frames, main, side: nav, kbq, kbres, settings: sandbox.window.settings, document,
    load(s) { sandbox.window.settings.load(JSON.parse(JSON.stringify(s))); },
    page(t) { const id = PAGE[t] || t; fire(side, 'click', { closest: (sel) => (sel === 'a[data-page]' ? { dataset: { page: id } } : null) }); return main.innerHTML; },
    pages() { return [...nav.innerHTML.matchAll(/data-page="([^"]+)"/g)].map((m) => TITLE[m[1]] || m[1]); },
    click(dataset, segKey) {   // segKey 给了：点的是 data-key=segKey 那组里 data-v=dataset.v 的按钮
      const btn = segKey ? { dataset: { v: dataset.v }, parentElement: { dataset: { key: segKey } } } : null;
      fire(main, 'click', { dataset: segKey ? {} : dataset, closest: (sel) => (sel === '.seg button' ? btn : null) });
    },
    change(target) { fire(main, 'change', Object.assign({ dataset: {}, classList: { contains: () => false, add() {} } }, target)); },
    // 按键：'j'、'G'、'C-a'（Ctrl）、'S- '（Shift）；target 不给就是页面本身
    key(k, target) {
      const ctrl = k.startsWith('C-'), shift = k.startsWith('S-');
      const ev = { key: ctrl || shift ? k.slice(2) : k, ctrlKey: ctrl, shiftKey: shift, metaKey: false, altKey: false, target: target || {}, preventDefault() { ev.stopped = true; } };
      (docOn.keydown || []).forEach((f) => f(ev));
      return ev;
    },
    input(target) { kbq.value = target.value; fire(kbq, 'input', target); },
    hit(i) { fire(side, 'click', { closest: (sel) => (sel === 'a[data-hit]' ? { dataset: { hit: String(i) } } : null) }); },
    // 拖：在 from（{ w: 'out:2' } 或 { wk: 'chat' }）上按下，挪过 pts 里的点，在最后一个点松手
    press(from, x, y) { (main.on.pointerdown || []).forEach((f) => f({ target: { dataset: from }, button: 0, clientX: x, clientY: y, preventDefault() {} })); },
    move(x, y) { (docOn.pointermove || []).forEach((f) => f({ clientX: x, clientY: y, preventDefault() {} })); },
    release() { (docOn.pointerup || []).forEach((f) => f({})); },
    drag(from, ...pts) { P.press(from, pts[0][0] + 100, pts[0][1] + 100); for (const [x, y] of pts) P.move(x, y); P.release(); },
    wheel: () => els.mwheel.innerHTML,
    ghost: () => els.mghost,
    cur() { const m = /data-page="([^"]+)" class="on"/.exec(nav.innerHTML); return m && (TITLE[m[1]] || m[1]); },
    sel() { const r = main.querySelectorAll('.kb'); return r[0] ? r[0].html : null; },
  });
}

T.section('设置面板网页');

it('起来先说 ready；load 以后每一页都画得出来、不报错', () => {
  const P = boot();
  same(P.posted[0], { type: 'ready' });
  P.load(STATE);
  const pages = P.pages();
  eq(pages.length, 7, '7 个一级入口（PRO-662 第 2 步），实际 ' + pages.length);
  for (const id of pages) {
    const h = P.page(id);
    ok(h.includes('<h1>'), id + ' 页该有标题');
    ok(!/undefined|NaN|\[object Object\]/.test(h.replace(/data-[a-z-]+="[^"]*"/g, '')), id + ' 页里有 undefined / NaN / [object Object]');
  }
});

// PRO-662：页、组、块的位置都照 settings-catalog.json。夹具（test-state.json）的 pages 是照目录排的样子，这里对账，免得夹具和目录各走各的；
// 页面认的块（blockHtml 里的 case）和目录里的块要一样多：目录里写了页面不认的块，那一块就画不出来；页面认的块目录里没有，就哪页都不放
it('设置目录（PRO-662）：夹具的页、组、entries 和 settings-catalog.json 一致；页面认的块和目录里的块不多不少', () => {
  same(STATE.pages.map((p) => p.id), DIR.page.map((p) => p.id), '页的顺序');
  for (const p of DIR.page) {
    const pg = STATE.pages.find((x) => x.id === p.id);
    eq(pg.title, p.name, p.id + ' 的页名');
    same(pg.groups.map((g) => g.id), p.group.map((g) => g.id), p.id + ' 的组');
    for (const g of p.group) {
      const fg = pg.groups.find((x) => x.id === g.id);
      same(fg.entries.map((e) => (e.block ? '块:' + e.block : e.key)), g.items, g.id + ' 的项');
      for (const e of fg.entries) if (e.block) eq(e.after, DIR.blocks[e.block].follows, e.block + ' 跟着的键');
      for (const m of fg.items) ok(g.items.includes(m.key), m.key + ' 不在目录的 ' + g.id + ' 组');
    }
  }
  ok(!('nav' in STATE), '分类表（设置分类.json）不用了');
  const body = src.slice(src.indexOf('function blockHtml(id)'), src.indexOf('function groupHtml('));
  same([...body.matchAll(/case '([^']+)':/g)].map((m) => m[1]).sort(), Object.keys(DIR.blocks).filter((b) => !DIR.blocks[b].jump).sort(), '页面画的块和目录里的块（跳转行不用页面单独画）');
  const raw = /const RAW_BLOCK = new Set\(\[([^\]]*)\]\)/.exec(src)[1].match(/'[^']+'/g).map((x) => x.slice(1, -1));
  for (const b of raw) ok(b in DIR.blocks, 'RAW_BLOCK 里的 ' + b + ' 不在目录');
});

it('按目录画（PRO-662）：组里照 entries 的顺序画设置项和块；行块和设置项同在一个 .items，整块单独放；跟着的键不在块也不画；画不出东西的组连小标题也不出', () => {
  const s = JSON.parse(JSON.stringify(STATE));
  const roam = STATE.pages.flatMap((p) => p.groups).flatMap((g) => g.items).find((m) => m.key === 'roam.enabled');
  s.pages = [{ id: 't', title: '试一页', note: '', groups: [
    { id: 't.a', name: '甲组', items: [roam], entries: [{ block: 'update' }, { key: 'roam.enabled' }, { block: 'roam.home', after: 'roam.enabled' }, { block: 'shortcuts' }, { block: 'sync' }] },
    { id: 't.b', name: '乙组', items: [], entries: [{ block: 'listen.vp', after: 'listen.wake' }, { key: 'listen.wake' }] },
  ] }];
  s.page = 't';
  const P = boot();
  P.load(s);
  const h = P.page('t');
  const at = ['data-act="update"', 'data-key="roam.enabled"', 'data-roam="home"', 'data-act="addShortcut"', '同步范围'].map((x) => h.indexOf(x));
  ok(at.every((x, i) => x > 0 && (i === 0 || x > at[i - 1])), '照 entries 的顺序：' + at.join(' '));
  eq(h.split('<div class="items">').length - 1, 2, '表格前一个 .items（更新、走动、家），表格后一个（同步范围）');
  has(h, '</div><table>', '表格在 .items 外面：前面那个 .items 先收尾');
  has(h, '<div class="grp" data-grp="t.a">甲组</div>', '小标题带组的标识（跳转过来滚到这里）');
  ok(!h.includes('乙组'), '乙组：项没声明、块跟着的键不在，一行都画不出来，小标题也不出');
  ok(!h.includes('data-act="vpEnroll"'), '声纹跟着 listen.wake，它不在就不画');
});

it('页面上每个 data-key 都是声明过的键（夏目本体那几项和几个特殊组除外）', () => {
  const P = boot();
  P.load(STATE);
  const bad = new Set();
  for (const id of P.pages()) {
    for (const m of P.page(id).matchAll(/data-key="([^"]+)"/g)) {
      const k = m[1];
      if (k.startsWith('natsume.') || k === 'tier' || k.startsWith('app:') || k.startsWith('line:') || k.startsWith('plugin:') || k.startsWith('preview:')) continue;
      if (!(k in STATE.kinds)) bad.add(id + ':' + k);
    }
  }
  same([...bad], [], '没声明过的键');
});

it('开关按 Lua 给的类型换值：bool 开 / 关 → true / false，数字档 → Number，选项照原样', () => {
  const P = boot();
  P.load(STATE);
  const boolKey = Object.keys(STATE.kinds).find((k) => STATE.kinds[k] === 'bool' && k.startsWith('chat.'));
  P.click({ v: 'off' }, boolKey);
  same(P.posted.pop(), { type: 'set', key: boolKey, value: false });
  P.click({ v: 'on' }, 'listen.wake');
  same(P.posted.pop(), { type: 'set', key: 'listen.wake', value: true });
  P.click({ v: '1.5' }, 'roam.fast');
  same(P.posted.pop(), { type: 'set', key: 'roam.fast', value: 1.5 });
  P.click({ v: 'whisper' }, 'listen.asr');
  same(P.posted.pop(), { type: 'set', key: 'listen.asr', value: 'whisper' });
  P.click({ v: 'off' }, 'natsume.muted');
  same(P.posted.pop(), { type: 'natsume', key: 'natsume.muted', value: true }, '夏目出声那项照旧反过来');
});

it('留在原桌面（#152 第二步）：「外观与位置」页有这一项，开 / 关发 true / false 给夏目本体', () => {
  const P = boot();
  P.load(STATE);
  const id = P.pages().find((x) => P.page(x).includes('data-key="natsume.mode"'));
  const h = P.page(id);
  has(h, '留在原桌面');
  has(h, 'data-key="natsume.stayDesktop"');
  P.click({ v: 'off' }, 'natsume.stayDesktop');
  same(P.posted.pop(), { type: 'natsume', key: 'natsume.stayDesktop', value: false });
  P.click({ v: 'on' }, 'natsume.stayDesktop');
  same(P.posted.pop(), { type: 'natsume', key: 'natsume.stayDesktop', value: true });
});

// ---- 快捷轮盘（11-12，取代右键菜单的列表）：点格、改、挪、删、拖进来、拖出去删，每一下都把整份交给 Lua（desktopMenu）
// 下面这些按 11-12 头一版的出厂那份（外圈 9 格）写；现在的出厂那份在「一直在听」后面多了「自动躲边」，外圈 10 格（第一条测）
const FACTORY = ['bigger', 'smaller', 'mute', 'hide', 'tea', 'study', 'wake', 'settings', 'quit', '-', 'mode:quiet', 'mode:normal', 'mode:more'];
// 轮盘上一点：第 ring 圈（out / in）一共 n 格里的第 i 格，f 是这一格里从起边到止边的几成（0.5 = 正中间，0.02 = 挨着起边那条分界线）
function at(ring, i, n, f = 0.5) {
  const step = 2 * Math.PI / n, a = -Math.PI / 2 - step / 2 + (i + f) * step, r = ring === 'out' ? 108 : 53;
  return [150 + r * Math.cos(a), 150 + r * Math.sin(a)];
}
// 一份 rows（照 Lua 的 describe）：内置项、分隔线、自己加的
function stateWith(list) {
  const s = JSON.parse(JSON.stringify(STATE)), cat = Object.fromEntries(s.desktop.menu.catalog.map((c) => [c.key, c]));
  s.desktop.menu.rows = list.map((e) => (e === '-' ? { t: 'sep' } : typeof e === 'object' ? { t: 'custom', name: e.name, cmd: e.command, sub: e.description }
    : cat[e] ? { t: 'item', key: e, label: cat[e].label, short: cat[e].short, desc: cat[e].desc } : { t: 'bad', key: e }));
  return s;
}
const S9 = () => stateWith(FACTORY);
const lastMenu = (P) => { const m = P.posted.pop(); eq(m && m.type, 'desktopMenu', '发的是 desktopMenu'); return m.value; };

it('快捷轮盘：照出厂那份画外圈 10 格（11-12 加了「自动躲边」）、内圈 3 格，键 1–9、0、Q W E；可选功能分组、已经在轮盘上的淡', () => {
  const P = boot();
  P.load(STATE);
  const h = P.page('启动器与快捷操作');
  has(h, '<div class="grp" data-grp="daily.menu">右键轮盘与菜单栏', '轮盘在「右键轮盘与菜单栏」那组（PRO-662 第 2 步）');
  eq((h.match(/data-w="out:/g) || []).length, 10); eq((h.match(/data-w="in:/g) || []).length, 3);
  has(h, 'class="wnum sel">1</text>'); has(h, '>0</text>'); has(h, '>Q</text>'); has(h, '>E</text>');
  has(h, 'aria-label="外圈第 8 格：自动躲边"', '自动躲边排在一直在听后面');
  has(h, '<span class="chip have" data-wk="edge" title="已经在轮盘上">自动躲边</span>', '可选功能里有「自动躲边」');
  ok(/<span>她<\/span>(?:(?!<div class="g">).)*data-wk="edge"/.test(h), '「自动躲边」在「她」那组');
  has(h, 'aria-label="外圈第 6 格：专注 25 分钟"');
  has(h, '<span class="chip have" data-wk="bigger"'); has(h, '<span class="chip" data-wk="reset">回原来大小</span>');
  has(h, 'data-wk="gesture"'); has(h, 'data-wk="app"'); has(h, 'data-wk="url"'); has(h, 'data-wk="cmd"');
  ok(h.indexOf('<span>档位</span>') < h.indexOf('<span>动作</span>') && h.indexOf('<span>打开</span>') < h.indexOf('<span>其他</span>'), '分组照预览的顺序');
  has(h, '外圈第 1 格（键 1）', '一开始选着外圈第一格');
});

it('快捷轮盘：点一格选中；「做什么」换成别的自带功能；已经在别的格子里的不换', () => {
  const P = boot();
  P.load(S9());
  P.page('启动器与快捷操作'); P.posted.length = 0;
  P.click({ w: 'out:4' });
  eq(P.posted.length, 0, '点格子只选中，不存');
  has(P.main.innerHTML, '外圈第 5 格（键 5）'); has(P.main.innerHTML, 'class="wseg sel" data-w="out:4"');
  P.change({ dataset: { wf: 'kind' }, value: 'chat', tagName: 'SELECT' });
  const v = lastMenu(P);
  same(v, FACTORY.slice(0, 4).concat(['chat'], FACTORY.slice(5)), '喝茶换成聊天');
  P.change({ dataset: { wf: 'kind' }, value: 'bigger', tagName: 'SELECT' });
  eq(P.posted.length, 0, '变大已经在第 1 格：不换');
  has(P.main.innerHTML, '「变大」已经在外圈第 1 格了');
  P.click({ w: 'in:1' });
  has(P.main.innerHTML, '内圈第 2 格（键 W）');
});

it('快捷轮盘：逆时针、顺时针、挪到另一圈、删掉；外圈至少 3 格、内圈最多 4 格', () => {
  const P = boot();
  P.load(S9());
  P.page('启动器与快捷操作'); P.posted.length = 0;
  P.click({ w: 'out:0' });
  P.click({ wmove: 'cw' });
  same(lastMenu(P).slice(0, 2), ['smaller', 'bigger'], '顺时针：和后一格换');
  has(P.main.innerHTML, '外圈第 2 格', '选着的跟着走');
  P.click({ wmove: 'ccw' });
  same(lastMenu(P).slice(0, 2), ['bigger', 'smaller'], '逆时针');
  P.click({ wmove: 'ccw' });
  eq(lastMenu(P)[8], 'bigger', '第一格再逆时针：转到最后一格');
  P.click({ w: 'out:0' });
  P.click({ wmove: 'ring' });
  same(lastMenu(P), ['smaller', 'mute', 'hide', 'tea', 'study', 'wake', 'settings', 'bigger', '-', 'mode:quiet', 'mode:normal', 'mode:more', 'quit'], '退出（转到第 1 格了）挪到内圈最后');
  has(P.main.innerHTML, '内圈第 4 格（键 R）');
  P.click({ w: 'out:0' });
  P.click({ wmove: 'ring' });
  eq(P.posted.length, 0, '内圈 4 格满了：不挪');
  has(P.main.innerHTML, '内圈满了（最多 4 格）');
  P.click({ wmove: 'del' });
  same(lastMenu(P).slice(0, 2), ['mute', 'hide'], '删掉第一格');
  // 外圈只剩 3 格时不让删、不让挪走
  P.load(stateWith(['bigger', 'smaller', 'hide', '-', 'mode:quiet']));
  P.page('启动器与快捷操作'); P.posted.length = 0;
  P.click({ w: 'out:1' });
  P.click({ wmove: 'del' }); P.click({ wmove: 'ring' });
  eq(P.posted.length, 0); has(P.main.innerHTML, '外圈至少留 3 格');
  // 内圈删到 0 格：不写分隔线
  P.click({ w: 'in:0' });
  P.click({ wmove: 'del' });
  same(lastMenu(P), ['bigger', 'smaller', 'hide']);
});

it('快捷轮盘：外圈加一格先放一个还没用上的自带功能；满了不加；回到出厂', () => {
  const P = boot();
  P.load(S9());
  P.page('启动器与快捷操作'); P.posted.length = 0;
  P.click({ wact: 'addOut' });
  same(lastMenu(P).slice(0, 10), FACTORY.slice(0, 9).concat(['reset']), '外圈第 10 格放「回原来大小」');
  has(P.main.innerHTML, '外圈第 10 格（键 0）');
  has(P.main.innerHTML, '>0</text>', '第 10 格的键是 0');
  P.click({ wact: 'addOut' });
  eq(P.posted.length, 0); has(P.main.innerHTML, '外圈满了（最多 10 格）');
  P.click({ wact: 'addIn' });
  same(lastMenu(P).slice(-4), ['mode:quiet', 'mode:normal', 'mode:more', 'top'], '内圈加「待在前面 / 回桌面」');
  P.click({ act: 'menuReset' });
  same(P.posted.pop(), { type: 'desktopMenu', act: 'reset' });
});

it('快捷轮盘：自己加的格子——她做一个动作、打开应用、网址（填了才存）、夏目命令、改名字', () => {
  const P = boot();
  P.load(S9());
  P.page('启动器与快捷操作'); P.posted.length = 0;
  P.click({ w: 'out:3' });
  P.change({ dataset: { wf: 'kind' }, value: 'gesture', tagName: 'SELECT' });
  same(lastMenu(P)[3], { name: '低头看纸', command: 'gesture:低头看纸' }, '动作先放动作包里第一个');
  has(P.main.innerHTML, '<select data-wf="g">'); has(P.main.innerHTML, '<option value="挥手">挥手</option>');
  P.change({ dataset: { wf: 'g' }, value: '挥手', tagName: 'SELECT' });
  same(lastMenu(P)[3], { name: '挥手', command: 'gesture:挥手' }, '换动作：自动起的名字跟着换');
  P.change({ dataset: { wf: 'name' }, value: ' 打招呼 ' });
  same(lastMenu(P)[3], { name: '打招呼', command: 'gesture:挥手' }, '改名字');
  P.change({ dataset: { wf: 'g' }, value: '点头', tagName: 'SELECT' });
  same(lastMenu(P)[3], { name: '打招呼', command: 'gesture:点头' }, '自己起的名字不跟着换');
  P.change({ dataset: { wf: 'kind' }, value: 'app', tagName: 'SELECT' });
  same(lastMenu(P)[3], { name: 'Safari', command: 'open:/Applications/Safari.app' });
  has(P.main.innerHTML, '<select data-wf="app">'); has(P.main.innerHTML, 'SampleChat 示例信使');
  P.change({ dataset: { wf: 'app' }, value: '/Applications/SampleChat.app', tagName: 'SELECT' });
  same(lastMenu(P)[3], { name: 'SampleChat 示例信使', command: 'open:/Applications/SampleChat.app' });
  P.change({ dataset: { wf: 'kind' }, value: 'url', tagName: 'SELECT' });
  ok(!lastMenu(P).some((e) => typeof e === 'object'), '网址空着：先不存这一格');
  has(P.main.innerHTML, 'class="wseg sel pend"', '没填好的格子虚线'); has(P.main.innerHTML, '填好上面那格才存');
  // Lua 存好回来（rows 里没有这一格）：页面上没填好的那格还在
  P.load(stateWith(FACTORY.slice(0, 3).concat(FACTORY.slice(4))));
  has(P.main.innerHTML, 'data-w="out:8"', '还是 9 格'); has(P.main.innerHTML, '<input class="txt mono" data-wf="url"');
  P.change({ dataset: { wf: 'url' }, value: 'https://www.bilibili.com/' });
  same(lastMenu(P)[3], { name: 'bilibili.com', command: 'open:https://www.bilibili.com/' }, '网址的名字用域名');
  P.change({ dataset: { wf: 'kind' }, value: 'cmd', tagName: 'SELECT' });
  P.posted.length = 0;
  P.change({ dataset: { wf: 'cmd' }, value: 'study:50' });
  same(lastMenu(P)[3], { name: 'study:50', command: 'study:50' });
});

it('快捷轮盘：老文件里自己加的项认得出是动作、应用、网址、命令；不认识的留着', () => {
  const P = boot();
  P.load(stateWith(['bigger', { name: '挥手', command: 'gesture:挥手' }, { name: 'Warp', command: 'open:/Applications/Warp.app' },
    { name: '文档', command: 'open:~/Documents' }, { name: '专注 50', command: 'study:50', description: '长一点' }, '飞起来', '-', 'mode:more']));
  const h = P.page('启动器与快捷操作');
  has(h, 'aria-label="外圈第 2 格：挥手"'); has(h, 'aria-label="外圈第 6 格：飞起来"');
  P.click({ w: 'out:2' });
  has(P.main.innerHTML, 'Warp（这台没装）', '别的 Mac 上的应用');
  P.click({ w: 'out:3' });
  has(P.main.innerHTML, 'value="~/Documents"');
  P.click({ w: 'in:0' }); P.posted.length = 0;
  P.click({ wmove: 'cw' });
  eq(P.posted.length, 0, '只有一格的圈转不了');
  P.click({ w: 'out:5' });
  has(P.main.innerHTML, '飞起来（这台不认识）');
  P.click({ wmove: 'ccw' });
  same(lastMenu(P), ['bigger', { name: '挥手', command: 'gesture:挥手' }, { name: 'Warp', command: 'open:/Applications/Warp.app' },
    { name: '文档', command: 'open:~/Documents' }, '飞起来', { name: '专注 50', command: 'study:50', description: '长一点' }, '-', 'mode:more'], '说明、不认识的、别的 Mac 上的应用都原样存回');
});

it('快捷轮盘·拖：从「可选功能」拖到格子中间换掉、拖到分界线插进去；已经在轮盘上的不让再放', () => {
  const P = boot();
  P.load(S9());
  P.page('启动器与快捷操作'); P.posted.length = 0;
  P.drag({ wk: 'chat' }, at('out', 2, 9));
  same(lastMenu(P).slice(0, 4), ['bigger', 'smaller', 'chat', 'hide'], '落在第 3 格中间：换掉静音');
  has(P.main.innerHTML, '外圈第 3 格');
  P.drag({ wk: 'reset' }, at('out', 1, 9, 0.03));
  same(lastMenu(P).slice(0, 4), ['bigger', 'reset', 'smaller', 'chat'], '落在第 1、2 格的分界线：插进去');
  P.drag({ wk: 'top' }, at('in', 2, 3, 0.97));
  same(lastMenu(P).slice(-4), ['mode:quiet', 'mode:normal', 'mode:more', 'top'], '内圈最后一条分界线上：插在最后');
  P.drag({ wk: 'tea' }, at('in', 0, 4));
  eq(P.posted.length, 0, '喝茶已经在外圈：不放'); has(P.main.innerHTML, '「喝茶」已经在外圈');
  P.drag({ wk: 'gesture' }, at('in', 1, 4, 0.02));
  eq(P.posted.length, 0, '内圈满了：不插'); has(P.main.innerHTML, '内圈满了');
  P.drag({ wk: 'gesture' }, at('in', 1, 4));
  same(lastMenu(P).slice(-4), ['mode:quiet', { name: '低头看纸', command: 'gesture:低头看纸' }, 'mode:more', 'top'], '动作落在内圈第 2 格：换掉平常');
  P.drag({ wk: 'url' }, [400, 400]);
  eq(P.posted.length, 0, '从「可选功能」拖出去又放在外面：什么都不做');
});

it('快捷轮盘·拖：格子拖到别的格子上互换、拖到分界线上插进去（能跨圈）、拖出轮盘删掉', () => {
  const P = boot();
  P.load(S9());
  P.page('启动器与快捷操作'); P.posted.length = 0;
  P.drag({ w: 'out:0' }, at('out', 3, 9));
  same(lastMenu(P).slice(0, 4), ['hide', 'smaller', 'mute', 'bigger'], '变大拖到第 4 格：互换');
  P.drag({ w: 'out:0' }, at('out', 3, 9, 0.03));
  same(lastMenu(P).slice(0, 4), ['smaller', 'mute', 'hide', 'bigger'], '第 1 格拖到第 3、4 格之间：插进去');
  P.drag({ w: 'in:0' }, at('out', 0, 9, 0.03));
  same(lastMenu(P).slice(0, 2), ['mode:quiet', 'smaller'], '内圈拖到外圈最前面');
  P.drag({ w: 'out:0' }, [150, 150 - 53]);
  const sw = lastMenu(P);
  eq(sw[0], 'mode:normal'); same(sw.slice(-3), ['-', 'mode:quiet', 'mode:more'], '外圈拖到内圈格子上：跨圈互换');
  // 拖出轮盘：一路上牌子写「松手删掉」，松手删掉
  const n = (P.main.innerHTML.match(/data-w="out:/g) || []).length;
  const [x, y] = at('out', 1, n);
  P.drag({ w: 'out:1' }, [x, y], [150, 310]);
  const v = lastMenu(P);
  eq(v.indexOf('-'), n - 1, '外圈少一格');
  has(P.main.innerHTML, '删掉了「');
  ok(P.ghost() && P.ghost().hidden, '松手后牌子收起');
  // 外圈只剩 3 格：拖出去不删
  P.load(stateWith(['bigger', 'smaller', 'hide']));
  P.page('启动器与快捷操作'); P.posted.length = 0;
  P.drag({ w: 'out:0' }, [150, 310]);
  eq(P.posted.length, 0); has(P.main.innerHTML, '外圈至少留 3 格');
  // 空的内圈：拖进去就是第一格
  P.drag({ w: 'out:0' }, [150, 150 - 53]);
  eq(P.posted.length, 0, '外圈 3 格时也不让挪进内圈');
  P.drag({ wk: 'tea' }, [150, 150 - 53]);
  same(lastMenu(P), ['bigger', 'smaller', 'hide', '-', 'tea'], '空内圈：拖进来就是第一格');
});

it('快捷轮盘·拖的时候：落点格子描边、分界线画插入线、拖出去牌子写「松手删掉」，松手牌子收起', () => {
  const P = boot();
  P.load(S9());
  P.page('启动器与快捷操作'); P.posted.length = 0;
  P.press({ w: 'out:0' }, 0, 0);
  P.move(...at('out', 3, 9));
  has(P.wheel(), 'class="wseg drop" data-w="out:3"'); eq(P.ghost().textContent, '变大'); eq(P.ghost().hidden, false);
  P.move(...at('out', 3, 9, 0.03));
  has(P.wheel(), 'class="wins"'); ok(!P.wheel().includes('wseg drop'), '分界线上不描格子');
  P.move(150, 310);
  eq(P.ghost().className, 'ghost del'); eq(P.ghost().textContent, '松手删掉「变大」');
  eq(P.posted.length, 0, '没松手不存');
  P.move(...at('out', 0, 9));
  P.release();
  eq(P.posted.length, 0, '放回自己那格：没变，不存');
  eq(P.ghost().hidden, true);
  P.press({ w: 'out:2' }, 10, 10); P.release();
  eq(P.posted.length, 0, '按下没挪就松手：不算拖');
  P.click({ w: 'out:2' });
  has(P.main.innerHTML, '外圈第 3 格（键 3）', '这下 click 是点选');
  P.drag({ w: 'out:0' }, at('out', 4, 9));
  P.click({ w: 'out:6' });
  has(P.main.innerHTML, '外圈第 5 格（键 5）', '拖完松手引起的那下 click 不算选中，选着的还是落下的那格');
  P.press({ w: 'out:6' }, 10, 10); P.release(); P.click({ w: 'out:6' });
  has(P.main.innerHTML, '外圈第 7 格（键 7）', '下一次点照常');
});

it('快捷轮盘·键盘：Tab 到格子上 ↩ 选中、← → 换格；j / k 能走到轮盘那行和右边各项，↩ 进格子', () => {
  const P = boot();
  P.load(STATE);
  P.page('启动器与快捷操作');
  P.key('Enter', { dataset: { w: 'out:2' } });
  has(P.main.innerHTML, '外圈第 3 格（键 3）');
  P.key(' ', { dataset: { w: 'in:0' } });
  has(P.main.innerHTML, '内圈第 1 格（键 Q）');
  const ev = P.key('ArrowRight', { dataset: { w: 'out:8' } });
  ok(ev.stopped, '← → 在格子上被吃掉，不翻行');
  P.key('l');
  for (let n = 0; n < 40 && !(P.sel() || '').startsWith('<div class="wkb'); n++) P.key('j');
  ok((P.sel() || '').startsWith('<div class="wkb'), 'j 能走到轮盘那行');
  P.key('j');
  ok((P.sel() || '').includes('位置'), '再 j 是右边的「位置」');
});

it('「全部忘掉」要点两下；「看看她记得什么」只在页面里展开', () => {
  const P = boot();
  P.load(STATE);
  P.click({ act: 'forgetAll' });
  eq(P.posted.length, 1, '点第一下不发');
  P.click({ act: 'forgetAll' });
  same(P.posted.pop(), { type: 'chatForget' });
  P.click({ act: 'memToggle' });
  eq(P.posted.length, 1);
});

it('按声明画（11-07 晚）：目录 7 个入口（PRO-662 第 2 步）、每页按小标题分组；总开关关着那几行淡；占位字、多行；挂上去的表格和按钮在', () => {
  const P = boot();
  const st = JSON.parse(JSON.stringify(STATE));
  P.load(st);
  const side = P.side.innerHTML;
  has(side, '<b>01</b>外观与位置'); has(side, '<b>07</b>系统与维护');
  ok(!side.includes('class="g"'), '不再有分类小标题');
  let h = P.page('语音与麦克风');
  has(h, '<div class="grp" data-grp="listen.always">唤醒与声纹'); has(h, '回声消除'); has(h, 'data-key="listen.hold"');
  has(h, 'data-act="vpEnroll"', '声纹那一行挂在「唤醒与声纹」里');
  h = P.page('聊天与问答');
  has(h, '<textarea data-key="chat.about"'); has(h, 'placeholder="キミ"'); has(h, 'data-act="memToggle"');
  for (const pg of st.pages) for (const g of pg.groups) for (const m of g.items) if (m.key === 'roam.enabled') m.value = false;
  P.load(st);
  h = P.page('外观与位置');
  ok(/class="item off"[^]*?data-key="roam.toEvent"/.test(h), '走动关着时分项淡');
  has(h, 'data-key="natsume.scale"'); has(h, 'data-roam="home"');
  has(P.page('桌面陪伴'), 'data-act="linesToggle"');
  has(P.page('启动器与快捷操作'), 'id="mwheel"'); has(P.page('启动器与快捷操作'), 'data-wact="addOut"');
  has(P.page('聊天与问答'), '<select data-key="ask.model">');
  has(P.page('系统与维护'), 'data-key="plugin:natsume-alarm-timer"', '学会的插件也能开关');
});

it('Whisper 下载按钮、回退信息和保存词表失败显示在对应页面', () => {
  const P = boot();
  const s = JSON.parse(JSON.stringify(STATE));
  const show = (state, text) => {
    s.listen.whisper = { state, text };
    s.listen.aecStatus = { recorder: 'ffmpeg', text: 'micrec 启动失败，已回退' };
    s.errors['vocab.apps'] = '保存语音词表失败';
    s.errors['llm.preference'] = '写盘失败';
    P.load(s);
    return P.page('语音与麦克风');
  };
  let h = show('missing', 'Whisper 模型未下载');
  has(h, 'data-act="downloadWhisper">下载模型');
  has(h, 'ffmpeg · micrec 启动失败');
  P.click({ act: 'downloadWhisper' });
  same(P.posted.at(-1), { type: 'downloadWhisper' });
  has(show('downloading', '正在下载'), 'data-act="downloadWhisper" disabled');
  has(show('failed', '下载失败'), '重新下载');
  h = show('ready', 'Whisper 模型已就绪');
  has(h, 'Whisper 模型已就绪');
  ok(!h.includes('data-act="downloadWhisper"'));
  has(P.page('启动器与快捷操作'), '保存语音词表失败');
  has(P.page('聊天与问答'), '写盘失败');
});

it('时间与提醒页分别授权日历和待办，打开页面不会请求授权', () => {
  const P = boot();
  P.load(STATE);
  const html = P.page('时间与提醒');
  for (const entity of ['events', 'reminders']) {
    has(html, 'data-entity="' + entity + '">授权并刷新</button>');
  }
  ok(!P.posted.some(msg => msg.type === 'authorizeRefresh'));
  P.click({ act: 'authorizeRefresh', entity: 'reminders' });
  same(P.posted.at(-1), { type: 'authorizeRefresh', entity: 'reminders' });
});

// #154 正文第 1 条：设置页里能直接修本机语音环境。89421c3d 上没有这一行，这条失败
it('本机语音环境那一行（#154）：缺 Python 时列出各项、给「修复」，点了发 voiceEnvFix；在修写进度、给「停」、Whisper 下载灰掉；修好后刷新、按钮不见；没修好写原因、能再修', () => {
  const P = boot();
  const s = JSON.parse(JSON.stringify(STATE));
  const items = (py, sv, vp) => [
    { name: '本机 Python', ok: py, text: py ? '在' : '找不到 ~/PycharmProjects/natsume/.venv/bin/python（没有夏目项目目录 ~/PycharmProjects/natsume）' },
    { name: 'Whisper 模型', ok: false, text: '未下载（下一行手动下载，约 1.6 GB）' },
    { name: 'SenseVoice 模型', ok: sv, text: sv ? '可用' : '要先修好本机 Python' },
    { name: '声纹模型', ok: vp, text: vp ? '在' : '没有' },
  ];
  const show = (env, whisper) => {
    s.listen.env = env;
    s.listen.whisper = whisper || { state: 'env_missing', text: '要先修好本机语音环境（见上面「本机语音环境」那一行）' };
    P.load(s);
    return P.page('语音与麦克风');
  };
  // 缺 Python，项目目录也不在：按钮旁写明会从 GitHub 拉到哪
  let h = show({ state: 'missing', fixable: true, running: false, clone: '~/PycharmProjects/natsume', items: items(false, false, true) });
  has(h, '<div class="nm">本机语音环境');
  has(h, '会从 GitHub 拉夏目项目到 ~/PycharmProjects/natsume');
  has(h, '要先修好本机语音环境（见上面「本机语音环境」那一行）', 'Whisper 那行只写一句短的');
  has(h, '本机 Python：找不到 ~/PycharmProjects/natsume/.venv/bin/python');
  has(h, '<span class="ok">声纹模型：在</span>'); has(h, '<span class="no">SenseVoice 模型：要先修好本机 Python</span>');
  has(h, 'data-act="voiceEnvFix">修复</button>');
  ok(h.indexOf('本机语音环境') < h.indexOf('本机 Whisper 模型'), '在 Whisper 那一行前面');
  P.posted.length = 0;
  P.click({ act: 'voiceEnvFix' });
  same(P.posted, [{ type: 'voiceEnvFix' }]);
  // 在修：写跑到哪了、给停；Whisper 下载按钮灰掉
  h = show({ state: 'missing', fixable: true, running: true, line: '建 natsume 的虚拟环境（uv sync，10:00:00 开始）', items: items(false, false, true) },
    { state: 'env_fixing', text: '正在修本机语音环境，修好后再下载 Whisper 模型' });
  has(h, '在修：建 natsume 的虚拟环境'); has(h, 'data-act="voiceEnvFixCancel">停</button>');
  ok(!h.includes('data-act="voiceEnvFix"'), '在修时不给第二个修复按钮');
  has(h, 'data-act="downloadWhisper" disabled');
  P.posted.length = 0;
  P.click({ act: 'voiceEnvFixCancel' });
  same(P.posted, [{ type: 'voiceEnvFixCancel' }]);
  // 修好：重新检查后的状态推过来，按钮不见，写修好了
  h = show({ state: 'ok', fixable: false, running: false, last: { ok: true, text: '本机语音环境修好了，Whisper 模型可以在下一行下载' }, items: items(true, true, true) },
    { state: 'missing', text: 'Whisper 模型未下载，可先使用 SenseVoice' });
  has(h, '<span class="ok">本机语音环境修好了'); has(h, '<span class="ok">本机 Python：在</span>');
  ok(!h.includes('data-act="voiceEnvFix'), '齐了：没有修复按钮');
  has(h, 'data-act="downloadWhisper">下载模型', 'Whisper 那一行能下载了');
  // 环境本来就齐、没修过：只列各项，没有按钮、没有结果字
  h = show({ state: 'ok', fixable: false, running: false, items: items(true, true, true) }, { state: 'ready', text: 'Whisper 模型已就绪' });
  has(h, '本机语音环境'); ok(!h.includes('data-act="voiceEnvFix'), '环境齐全：不出现修复按钮');
  // 没修好：写原因（固定文本 + 脚本的「注意」），按钮写再修一次；起不来时 Lua 记的出错行也显示
  s.errors['listen.env'] = 'Whisper 模型正在下载，下完再修';
  h = show({ state: 'missing', fixable: true, running: false, last: { ok: false, text: '没修好：还缺 找不到 ~/PycharmProjects/natsume/.venv/bin/python。修复脚本说：没有 uv。' },
    items: items(false, false, true) });
  has(h, '<span class="no">没修好：还缺'); has(h, '没有 uv');
  ok(!h.includes('从 GitHub 拉'), '项目目录在（没给 clone）：不写会去拉');
  has(h, 'data-act="voiceEnvFix">再修一次</button>');
  has(h, '<div class="err">Whisper 模型正在下载，下完再修</div>');
  ok(!/undefined|NaN|\[object Object\]/.test(h.replace(/data-[a-z-]+="[^"]*"/g, '')), '没有 undefined');
});

it('#154 搜索：「语音环境」「python」落到本机语音环境那一行', () => {
  const P = boot();
  const s = JSON.parse(JSON.stringify(STATE));
  s.listen.env = { state: 'missing', fixable: true, running: false, items: [{ name: '本机 Python', ok: false, text: '找不到' }] };
  P.load(s);
  for (const q of ['语音环境', 'python', '修复语音环境']) {
    P.page('桌面陪伴');
    const box = { id: 'kbq', value: q };
    P.input(box);
    same(firstHits(P, 1), ['本机语音环境 · 语音与麦克风'], q);
    P.key('Enter', box);
    eq(P.cur(), '语音与麦克风', q);
    has(P.sel(), '<div class="nm">本机语音环境', q + ' 选着那一行');
  }
});

it('声纹那一行（11-07 晚）：没模型给下载、没录给「录声纹」、录过写日期、录的时候写念哪句、在算；按钮发对消息', () => {
  const P = boot();
  const s = JSON.parse(JSON.stringify(STATE));
  const show = (vp) => { s.listen.vp = vp; P.load(s); return P.page('语音与麦克风'); };
  let h = show({ model: false, total: 5 });
  has(h, 'data-act="vpDownload"'); has(h, '27 MB');
  h = show({ model: true, total: 5, on: true, devices: [], mic: 'MacBook Pro Microphone' });
  has(h, '给现在这个麦克风录（念 5 句）'); has(h, '还没录');
  h = show({ model: true, total: 5, on: true, mic: 'MacBook Pro Microphone', devices: [{ name: 'Hamster Bud', date: '2026-11-07 17:52', n: 5 }] });
  has(h, 'Hamster Bud · 2026-11-07 17:52 · 5 句'); has(h, '现在用的「MacBook Pro Microphone」还没录'); has(h, '给现在这个麦克风录');
  h = show({ model: true, total: 5, on: true, mic: 'Hamster Bud', profile: { date: '2026-11-07 17:52', n: 5 },
    devices: [{ name: 'Hamster Bud', date: '2026-11-07 17:52', n: 5 }], last: { ok: true, msg: '「Hamster Bud」的声纹录好了（5 句）' } });
  has(h, 'Hamster Bud（现在用的）'); has(h, '重新录这个麦克风（念 5 句）'); has(h, '的声纹录好了');
  has(h, 'data-vp-forget="Hamster Bud"');
  h = show({ model: true, total: 5, phase: 'rec', i: 2, line: '夏目，今天天气怎么样' });
  has(h, '念：「夏目，今天天气怎么样」'); has(h, '第 2/5 句'); has(h, 'data-act="vpCancel"');
  h = show({ model: true, total: 5, phase: 'enroll' });
  has(h, '在算');
  h = show(undefined);
  has(h, '口令插件没起来');
  P.posted.length = 0;
  P.click({ act: 'vpEnroll' }); P.click({ act: 'vpCancel' }); P.click({ act: 'vpDownload' }); P.click({ vpForget: 'Hamster Bud' });
  same(P.posted, [{ type: 'vpEnroll' }, { type: 'vpCancel' }, { type: 'vpDownload' }, { type: 'vpForget', name: 'Hamster Bud' }]);
});

it('当前页显示待选的设置和两边的值，按钮带回这一次的冲突编号', () => {
  const P = boot();
  P.load({ ...STATE, settingConflicts: { 'chat.name': { id: 'first', mine: '<新名>' } } });
  const h = P.main.innerHTML;
  has(h, 'chat.name · 设置冲突'); has(h, '&lt;新名&gt;'); has(h, '默认值（文件中已删除）');
  for (const choice of ['mine', 'disk']) {
    has(h, `data-choice="${choice}" data-setting="chat.name" data-id="first"`);
    P.click({ choice, setting: 'chat.name', id: 'first' });
    same(P.posted.pop(), { type: 'resolveSetting', key: 'chat.name', id: 'first', choice });
  }
});

it('同一面板第二次冲突漏掉整页回传，按键读回当前冲突并保留搜索', () => {
  const P = boot(), key = 'listen.wakeIdle';
  const first = { id: 'first', mine: 15, disk: 20 };
  const second = { id: 'second', mine: 16, disk: 22 };
  const readback = () => P.timers.splice(0).forEach(fn => fn());
  P.load({ ...STATE, settingConflicts: { [key]: first } });
  P.input({ value: '停听秒数' }); P.hit(0);
  P.click({ choice: 'mine', setting: key, id: first.id });
  P.load(STATE);  // 第一轮已解决，按钮消失
  readback();
  P.posted.length = 0;
  P.change({ dataset: { key, min: 3, max: 30 }, value: '16', classList: { contains: c => c === 'num' } });
  // 第二轮没有 Lua 的整页 load。下一次消息只读取这一项，不重放刚才的保存。
  readback();
  same(P.posted, [{ type: 'set', key, value: 16 }, { type: 'readSettingConflict', key, id: '' }]);
  P.settings.syncConflict({ key, previous: '', conflict: second, value: 22 });
  has(P.main.innerHTML, '本次修改 16 · 磁盘上的值 22');
  for (const choice of ['mine', 'disk']) {
    has(P.main.innerHTML, `data-choice="${choice}" data-setting="${key}" data-id="second"`);
  }
  eq(P.kbq.value, '停听秒数');
  P.settings.syncConflict({ key, previous: '', conflict: first, value: 20 });
  ok(!P.main.innerHTML.includes('data-id="first"'), '迟到的回执不能换回旧按钮');
  P.posted.length = 0;
  P.click({ choice: 'disk', setting: key, id: second.id });
  readback();
  same(P.posted, [{ type: 'resolveSetting', key, id: second.id, choice: 'disk' },
    { type: 'readSettingConflict', key, id: second.id }]);
  P.settings.syncConflict({ key, previous: second.id, value: 22 });
  ok(!P.main.innerHTML.includes('data-choice='), '已解决的冲突收起');
  ok(/data-key="listen\.wakeIdle"[^>]*value="22"/.test(P.main.innerHTML), '显示选定的磁盘值');
});

it('更新那一行（#145）：写同步范围；两台改了同一项时列出项和两边的值，按钮发 updatePrefer', () => {
  const P = boot();
  const s = JSON.parse(JSON.stringify(STATE));
  s.update = { busy: false, text: '两台都改了同一项设置（2 项）', conflicts: [
    { file: 'settings.json', key: 'listen.wakeIdle', mine: '12', theirs: '15' },
    { file: 'voice-vocabulary.json', key: '应用 › Safari', mine: '["网页应用"]', theirs: 'null' },
    { file: 'settings.json', key: 'roam.mouse', mine: 'null', theirs: 'true' },
    { file: 'context-menu.json', key: '菜单', mine: JSON.stringify(Array(30).fill('bigger')), theirs: '["mute"]' },
    { file: 'context-menu.json', key: '（整个文件）', mine: 'null', theirs: 'null' },
  ] };
  P.load(s);
  const h = P.page('系统与维护');
  has(h, '同步范围'); has(h, 'settings.json'); has(h, '密钥只在本机钥匙串'); has(h, '声纹和系统授权每台各录各给');
  has(h, '<b>listen.wakeIdle</b>：这台 <code>12</code> · GitHub 上 <code>15</code>');
  has(h, '<b>应用 › Safari</b>'); has(h, 'GitHub 上 <code>（删掉了）</code>', '删掉的写明');
  has(h, '<b>roam.mouse</b>：这台 <code>（回到默认）</code>', 'settings.json 删一项 = 回到默认');
  const long = /<b>菜单<\/b>：这台 <code>([^<]*)<\/code>/.exec(h);
  ok(long && long[1].endsWith('…') && long[1].replace(/&quot;/g, '"').length === 60, '长的值截到 60 字');
  has(h, 'context-menu.json：两边都改了，有一边不是合法的 JSON'); ok(!h.includes('<b>（整个文件）</b>'), '整份冲突不写成两边都删了');
  has(h, 'data-act="updatePrefer" data-v="ours">保留这台的'); has(h, 'data-act="updatePrefer" data-v="theirs">用 GitHub 上的');
  P.click({ act: 'updatePrefer', v: 'theirs' });
  same(P.posted.pop(), { type: 'updatePrefer', v: 'theirs' });
  P.click({ act: 'updatePrefer', v: 'ours' });
  same(P.posted.pop(), { type: 'updatePrefer', v: 'ours' });
  s.update = { busy: true, text: '在按选的那边合并设置…', conflicts: s.update.conflicts };
  P.load(s);
  ok(!P.page('系统与维护').includes('updatePrefer'), '在跑时不给再选');
});

it('插件页（11-07 晚）：一行一个，核心的不给开关，关了的写关着；开关发 plugin 消息；没有插件管理时写一句', () => {
  const P = boot();
  const s = JSON.parse(JSON.stringify(STATE));
  s.plugins = [
    { name: 'launcher', state: '起了', core: true, about: '启动器 · 核心插件' },
    { name: 'natsume-alarm', state: '起了', core: false, about: '夏目 · 闹钟', learned: true, errors: 2, lastError: '技能 set_alarm：attempt to call a nil value' },
    { name: 'natsume-roam', state: '关了', core: false, reason: '本机关掉了', about: '夏目 · 走动' },
  ];
  P.load(s);
  const h = P.page('系统与维护');
  has(h, '核心'); ok(!h.includes('data-key="plugin:launcher"'), '核心的没有开关');
  has(h, 'data-key="plugin:natsume-alarm"'); has(h, '夏目 · 走动 · 关着：本机关掉了');
  has(h, '最近出错 2 次：技能 set_alarm：attempt to call a nil value');
  // 键盘：这一行 ␣ 切开关、↩ 按「改一改」
  P.key('l'); for (let n = 0; n < 5 && !(P.sel() || '').includes('natsume-alarm'); n++) P.key('j');
  P.key(' '); same(P.posted.pop(), { type: 'plugin', name: 'natsume-alarm', on: false });
  P.key('h');
  P.click({ v: 'off' }, 'plugin:natsume-alarm');
  same(P.posted.pop(), { type: 'plugin', name: 'natsume-alarm', on: false });
  P.click({ v: 'on' }, 'plugin:natsume-roam');
  same(P.posted.pop(), { type: 'plugin', name: 'natsume-roam', on: true });
  delete s.plugins; P.load(s);
  has(P.page('系统与维护'), '插件管理没起来');
});

it('切页告诉 Lua 记下来；出错的项下面写原因', () => {
  const P = boot();
  const s = JSON.parse(JSON.stringify(STATE));
  s.errors = { 'listen.wakeIdle': '要在 3 到 30 秒之间。' };
  P.load(s);
  const h = P.page('语音与麦克风');
  same(P.posted.pop(), { type: 'page', p: PAGE['语音与麦克风'] }, '记的是页的标识，不是页名（PRO-662）');
  has(h, '要在 3 到 30 秒之间。');
});

it('纯键盘（11-07 晚）：目录里 j / k 换页、gg / G 头尾；l 进右边、j / k 一行一行、h 回目录；q 关', () => {
  const P = boot();
  P.load(STATE);
  const pages = P.pages(), first = P.cur();
  eq(first, pages[0] === first ? pages[0] : first);
  P.key('j');
  eq(P.cur(), pages[pages.indexOf(first) + 1], 'j 下一页');
  same(P.posted.pop(), { type: 'page', p: PAGE[P.cur()] }, '换页告诉 Lua');
  P.key('k');
  eq(P.cur(), first, 'k 上一页');
  P.key('G'); eq(P.cur(), pages[pages.length - 1], 'G 最后一页');
  P.key('g'); P.key('g'); eq(P.cur(), pages[0], 'gg 第一页');
  P.page('语音与麦克风');
  ok(P.sel() === null, '在目录里时右边没选着的');
  P.key('l');
  ok(P.sel() && P.sel().includes('class="item'), 'l 进右边，选着第一行');
  const a = P.sel();
  P.key('j'); ok(P.sel() !== a, 'j 下一行');
  P.key('k'); eq(P.sel(), a, 'k 回来');
  P.key('k'); eq(P.sel(), a, '顶上再 k 不动');
  P.key('h'); ok(P.sel() === null, 'h 回目录');
  P.key('j'); ok(P.cur() !== '语音与麦克风', '回了目录 j 又是换页');
  P.posted.length = 0;
  ok(P.key('q').stopped); same(P.posted, [{ type: 'close' }]);
});

it('纯键盘：␣ 开关、选项轮着换（Shift 倒着），⌃A / ⌃X 数字加减，按钮那行按按钮，i 进框', () => {
  const P = boot();
  P.load(STATE);
  P.page('语音与麦克风'); P.key('l');
  // 找一行开关、一行数字框、一行按钮
  const go = (pred) => { P.key('g'); P.key('g'); for (let n = 0; n < 200 && !pred(P.sel() || ''); n++) P.key('j'); ok(pred(P.sel() || ''), '找到那一行'); };
  go((h) => h.includes('data-key="listen.aec"'));
  const on = STATE.pages.flatMap((p) => p.groups).flatMap((g) => g.items).find((m) => m.key === 'listen.aec').value;
  P.posted.length = 0;
  P.key(' ');
  same(P.posted.pop(), { type: 'set', key: 'listen.aec', value: !on }, '␣ 开关换成另一边');
  go((h) => h.includes('data-key="listen.wakeIdle"'));
  const v = Number(/data-key="listen.wakeIdle"[^>]*value="([^"]*)"/.exec(P.sel())[1]);
  P.key('C-a');
  same(P.posted.pop(), { type: 'set', key: 'listen.wakeIdle', value: v + 1 }, '⌃A 加一格');
  P.key('C-x');
  same(P.posted.pop(), { type: 'set', key: 'listen.wakeIdle', value: v - 1 }, '⌃X 减一格');
  P.focused = null; P.key('i'); ok(P.focused && P.focused.includes('listen.wakeIdle'), 'i 进数字框');
  go((h) => h.includes('data-act="vpEnroll"') || h.includes('data-act="vpDownload"'));
  P.posted.length = 0;
  P.key('Enter');
  ok(['vpEnroll', 'vpDownload'].includes((P.posted.pop() || {}).type), '↩ 按这行的按钮');
  // 选项：有三个以上的 seg，␣ 往后、Shift-␣ 往前
  go((h) => h.includes('<span class="seg" data-key="listen.wakeSense"'));
  P.posted.length = 0;
  P.key(' '); P.key('S- ');
  eq(P.posted.length, 2, '换了两下');
  ok(P.posted[0].value !== P.posted[1].value, '往后、往前不是同一个');
});

it('搜索（11-12 用户：找不到声纹重录的按钮）：目录顶上常驻框；/ 进框；结果列在框下面、点一条跳过去；↩ 跳第一个，n / N；Esc 清空', () => {
  const P = boot();
  P.load(STATE);
  P.key('/');
  ok(P.kbq.focused, '/ 进目录顶上的搜索框');
  const box = { id: 'kbq', value: '回声消除' };
  P.input(box);
  has(P.kbres.innerHTML, '个对得上', '框下面写几个对得上');
  has(P.kbres.innerHTML, '<span>语音与麦克风</span>', '每条写在哪页');
  P.key('Enter', box);
  eq(P.cur(), '语音与麦克风', '跳到那页');
  ok(P.sel().includes('回声消除'), '选着那一行');
  // 单独画的行（声纹）也搜得到，连按钮上的字
  P.input({ id: 'kbq', value: '重新录' });
  has(P.kbres.innerHTML, '声纹<span>语音与麦克风</span>', '声纹那行（按钮上写着重新录）');
  P.page('外观与位置');
  P.hit(0);
  eq(P.cur(), '语音与麦克风', '点结果跳过去');
  has(P.sel(), '<div class="nm">声纹', '选着声纹那一行');
  P.input({ id: 'kbq', value: '秒' });
  P.key('Enter', { id: 'kbq' });
  const one = P.cur() + P.sel();
  P.key('n'); const two = P.cur() + P.sel();
  ok(one !== two, 'n 下一个');
  P.key('N'); eq(P.cur() + P.sel(), one, 'N 回上一个');
  P.key('Escape', { id: 'kbq', value: '秒' });
  eq(P.kbres.innerHTML, '', 'Esc 清空结果');
  P.posted.length = 0; P.key('Escape'); same(P.posted, [{ type: 'close' }], '再 Esc 关面板');
});

it('密钥页（#232）：没存给「配置密钥」、存了给「更换密钥」，点了让 Lua 弹框；不再给命令行命令；存的结果写在那一行', () => {
  const P = boot();
  const s = JSON.parse(JSON.stringify(STATE));
  s.keys = {
    fish: { service: 'fish-audio', stored: false },
    deepseek: { service: 'deepseek-api', stored: true, test: 'bad' },
    soniox: { service: 'soniox-api', stored: true, test: 'ok', note: '存好了。可以点「测一下」看对方认不认。' },
  };
  P.load(s);
  let h = P.page('系统与维护');
  // PRO-662 第 2 步：密钥和插件列表同在「系统与维护」，插件的介绍里本来就有「命令行」二字，只查密钥那一组
  const keysPart = h.slice(h.indexOf('data-grp="keys.list"'));
  ok(keysPart.includes('data-setkey="fish"'), '切出来的是密钥那一组');
  ok(!/security|命令行|read -s|add-generic-password/.test(keysPart), '不再让用户去命令行粘命令');
  has(h, '<button class="btn" data-setkey="fish">配置密钥</button>');
  has(h, '<button class="btn" data-setkey="deepseek">更换密钥</button>');
  has(h, '<button class="btn" data-setkey="soniox">更换密钥</button>');
  has(h, 'data-test="deepseek">测一下</button><button class="btn" data-setkey="deepseek">', '「测一下」在前：存了的行回车照旧是测一下，不弹框');
  ok(!h.includes('data-test="fish"'), '没存的不给「测一下」');
  has(h, '存好了。可以点「测一下」看对方认不认。');
  P.posted.length = 0;
  P.click({ setkey: 'fish' });
  same(P.posted, [{ type: 'promptKey', name: 'fish' }]);
  s.keys.fish = { service: 'fish-audio', stored: false, note: '没存上：里面有空格、引号或换行，不像密钥。原来的密钥没动。', bad: true };
  P.load(s);
  h = P.page('系统与维护');
  has(h, '<div class="note no">没存上：里面有空格、引号或换行，不像密钥。原来的密钥没动。</div>', '失败原因用错误色');
});

// #157 搜索定位（PR2）：issue 验收里的几条「从搜索找到」，常用叫法也能搜；结果先列名字和常用叫法对上的，↩ 落到那一行
function firstHits(P, n) {
  return [...P.kbres.innerHTML.matchAll(/data-hit="\d+"[^>]*>([^<]*)<span>([^<]*)<\/span>/g)].slice(0, n).map((m) => m[1] + ' · ' + m[2]);
}
it('#157 搜索：「固定夏目位置」第一条是走动总开关、第二条是家，↩ 落到走动那一行', () => {
  const P = boot();
  P.load(STATE);
  const box = { id: 'kbq', value: '固定夏目位置' };
  P.input(box);
  same(firstHits(P, 2), ['走动 · 外观与位置', '家 · 外观与位置'], '前两条');
  P.key('Enter', box);
  eq(P.cur(), '外观与位置');
  has(P.sel(), 'data-key="roam.enabled"', '选着走动那一行');
  P.input({ id: 'kbq', value: '固定位置' });
  same(firstHits(P, 2), ['走动 · 外观与位置', '家 · 外观与位置'], '「固定位置」也一样');
});

it('#157 搜索：「下载 Whisper」（空格分开、不分先后，不打空格也行）落到本机 Whisper 模型那一行；模型已就绪、没有下载按钮时也找得到', () => {
  const P = boot();
  const s = JSON.parse(JSON.stringify(STATE));
  for (const [state, text] of [['missing', 'Whisper 模型未下载，可先使用 SenseVoice'], ['ready', 'Whisper 模型已就绪']]) {
    s.listen.whisper = { state, text };
    P.load(s);
    P.page('外观与位置');
    for (const q of ['下载 Whisper', 'whisper 下载', '下载whisper']) {
      const box = { id: 'kbq', value: q };
      P.input(box);
      same(firstHits(P, 1), ['本机 Whisper 模型 · 语音与麦克风'], state + ' · ' + q);
      P.key('Enter', box);
      eq(P.cur(), '语音与麦克风');
      has(P.sel(), '<div class="nm">本机 Whisper 模型', state + ' · ' + q + ' 选着那一行');
    }
  }
});

it('#157 搜索：「录声纹」落到声纹那一行（录过的按钮写「重新录这个麦克风」也找得到）', () => {
  const P = boot();
  P.load(STATE);
  const box = { id: 'kbq', value: '录声纹' };
  P.input(box);
  same(firstHits(P, 1), ['声纹 · 语音与麦克风']);
  P.key('Enter', box);
  eq(P.cur(), '语音与麦克风');
  has(P.sel(), '<div class="nm">声纹');
});

it('#157 搜索：「改右键轮盘」「右键菜单」落到「日常」的快捷轮盘（不是 .item 的那一块）', () => {
  const P = boot();
  P.load(STATE);
  for (const q of ['改右键轮盘', '右键菜单', '快捷轮盘']) {
    P.page('外观与位置');
    const box = { id: 'kbq', value: q };
    P.input(box);
    same(firstHits(P, 1), ['快捷轮盘 · 启动器与快捷操作'], q);
    P.key('Enter', box);
    eq(P.cur(), '启动器与快捷操作', q);
    has(P.sel() || '', 'class="wkb"', q + ' 选着轮盘那一行');
  }
});

it('#157 搜索：「检查更新」落到更新那一行', () => {
  const P = boot();
  P.load(STATE);
  P.page('桌面陪伴');
  const box = { id: 'kbq', value: '检查更新' };
  P.input(box);
  same(firstHits(P, 1), ['更新 · 系统与维护']);
  P.key('Enter', box);
  eq(P.cur(), '系统与维护');
  has(P.sel(), '<div class="nm">更新');
});

it('#157 搜索：收着的「她说的话」也搜得到，↩ 自动展开、落到那一句', () => {
  const P = boot();
  P.load(STATE);
  ok(!P.page('桌面陪伴').includes('data-line="greet.noEvent"'), '默认收着');
  const box = { id: 'kbq', value: '早上没日程' };
  P.input(box);
  same(firstHits(P, 1), ['早上没日程 · 桌面陪伴']);
  P.key('Enter', box);
  eq(P.cur(), '桌面陪伴');
  has(P.main.innerHTML, 'data-act="linesToggle">收起', '展开了');
  has(P.sel(), 'data-line="greet.noEvent"', '选着那一句');
});

it('#157 搜索：快捷轮盘右边编辑格里的「位置 / 做什么 / 挪」不单独算结果', () => {
  const P = boot();
  P.load(STATE);
  // 编辑格里有哪几行，从画出来的 .wrow 现取（PRO-662 独立审查：别写死名字，编辑格改名时照样拦得住）；先选一格，编辑格才有那几行
  P.page('启动器与快捷操作');
  P.click({ w: 'out:0' });
  const wrow = new Set([...P.main.innerHTML.matchAll(/<div class="item wrow"><div class="nm">([^<]*)/g)].map((m) => m[1]));
  ok(wrow.size >= 2 && wrow.has('做什么'), '编辑格画出了几行：' + [...wrow].join('、'));
  for (const q of ['做什么', '逆时针']) {
    P.input({ id: 'kbq', value: q });
    const hits = firstHits(P, 12);
    ok(!hits.some((x) => wrow.has(x.slice(0, x.lastIndexOf(' · ')))), q + ' 不该列出编辑格里的行：' + hits.join('、'));
  }
});

it('#157 搜索：常用叫法「静音」「隐藏」排第一、落到「出声」「显示」那一行', () => {
  const P = boot();
  P.load(STATE);
  for (const [q, name, key, pg] of [['静音', '出声', 'natsume.muted', '聊天与问答'], ['隐藏', '显示', 'natsume.hidden', '外观与位置']]) {   // 出声是全局的，第 2 步放进「聊天与问答 › 全局声音」（#157 11-29 用户定）
    P.page('桌面陪伴');
    const box = { id: 'kbq', value: q };
    P.input(box);
    same(firstHits(P, 1), [name + ' · ' + pg], q);
    P.key('Enter', box);
    has(P.sel(), `data-key="${key}"`, q + ' 选着那一行');
  }
});

it('聊天朗读（PRO-664）：聊天页有这个开关，开 / 关发 true / false 给 Lua；关着时选着「关」；两个失效项没有了', () => {
  const P = boot();
  P.load(STATE);
  let h = P.page('聊天与问答');
  has(h, '聊天朗读');
  has(h, 'data-key="natsume.chatRead"');
  ok(!h.includes('连续对话') && !h.includes('等你多久'), '「连续对话」「等你多久」还在');
  P.click({ v: 'off' }, 'natsume.chatRead');
  same(P.posted.pop(), { type: 'natsume', key: 'natsume.chatRead', value: false });
  P.click({ v: 'on' }, 'natsume.chatRead');
  same(P.posted.pop(), { type: 'natsume', key: 'natsume.chatRead', value: true });
  const off = JSON.parse(JSON.stringify(STATE));
  off.chat.read = false;
  P.load(off);
  h = P.page('聊天与问答');
  has(h, 'data-key="natsume.chatRead"><button data-v="on" class="">开</button><button data-v="off" class="on">关</button>', '关着时该选着「关」');
});

it('聊天朗读（PRO-664）搜索：「聊天朗读」「关聊天朗读」第一条是聊天页那一行，↩ 落上去', () => {
  const P = boot();
  P.load(STATE);
  for (const q of ['聊天朗读', '关聊天朗读']) {
    P.page('桌面陪伴');
    const box = { id: 'kbq', value: q };
    P.input(box);
    same(firstHits(P, 1), ['聊天朗读 · 聊天与问答'], q);
    P.key('Enter', box);
    has(P.sel(), 'data-key="natsume.chatRead"', q + ' 选着那一行');
  }
});

it('#157 搜索：小标题也搜得到：「唤醒与声纹」列出那一组的项', () => {
  const P = boot();
  P.load(STATE);
  P.input({ id: 'kbq', value: '唤醒与声纹' });
  const hits = firstHits(P, 12);
  ok(hits.includes('一直在听 · 语音与麦克风') && hits.includes('唤醒灵敏度 · 语音与麦克风'), '该列出唤醒与声纹那组：' + hits.join('、'));
});

// 验收预核对（#233）三条：目标不在了、Esc 回原页、↑↓ 选结果
it('#157 搜索：目标不在了（插件停用）不高亮别的行，结果里写「现在不在」；面板收到新状态就重算结果', () => {
  const P = boot();
  P.load(STATE);
  const off = JSON.parse(JSON.stringify(STATE));   // 走动插件停用：它声明的项都撤了
  for (const pg of off.pages) for (const g of pg.groups) g.items = g.items.filter((m) => !m.key.startsWith('roam.'));
  P.page('桌面陪伴');
  const box = { id: 'kbq', value: '固定夏目位置' };
  P.input(box);
  same(firstHits(P, 2), ['走动 · 外观与位置', '家 · 外观与位置'], '停用前');
  P.load(off);
  const hits = firstHits(P, 12);
  ok(hits[0] && hits[0].startsWith('走动 · 现在不在'), '重算后第一条写走动现在不在：' + hits.join('、'));
  ok(!hits.includes('家 · 外观与位置'), '家挂在走动后面，走动不在它也不在：' + hits.join('、'));
  P.key('Enter', box);
  eq(P.cur(), '桌面陪伴', '不跳页');
  eq(P.sel(), null, '不高亮别的行');
  P.hit(0);
  eq(P.cur(), '桌面陪伴', '点「现在不在」那条也不跳');
  eq(P.sel(), null, '点了也不高亮');
  P.input({ id: 'kbq', value: '录声纹' });
  P.key('Enter', { id: 'kbq' });
  eq(P.cur(), '语音与麦克风', '别的照常能跳');
});

// 新 MBP M1 独立审查（11-30，#233「必须修」）：先跳到一行、它高亮着，再点「现在不在」那条：上一次的高亮和选着的行都要清掉，
// 不然看着像这次跳过去的结果，␣ ↩ 也还会按到那一行
it('#157 搜索：点「现在不在」那条，清掉上一次跳过去的高亮，␣ ↩ 不再按到那一行', () => {
  const P = boot();
  P.load(STATE);
  P.page('桌面陪伴');
  const box = { id: 'kbq', value: '录声纹' };
  P.input(box);
  P.key('Enter', box);
  eq(P.cur(), '语音与麦克风');
  has(P.sel(), '<div class="nm">声纹', '先跳到声纹那一行');
  const off = JSON.parse(JSON.stringify(STATE));   // 走动插件停用
  for (const pg of off.pages) for (const g of pg.groups) g.items = g.items.filter((m) => !m.key.startsWith('roam.'));
  P.load(off);
  has(P.sel(), '<div class="nm">声纹', '收到新状态，声纹那行照旧高亮');
  P.input({ id: 'kbq', value: '固定夏目位置' });
  ok((firstHits(P, 1)[0] || '').startsWith('走动 · 现在不在'), '第一条是走动现在不在：' + firstHits(P, 3).join('、'));
  P.hit(0);
  eq(P.cur(), '语音与麦克风', '不跳页');
  eq(P.sel(), null, '上一次的高亮清掉了');
  has(P.kbres.innerHTML, 'data-hit="0" class="at gone"', '点的那条标成选着');
  P.posted.length = 0;
  P.key(' '); P.key('Enter'); P.key('i');
  same(P.posted, [], '␣ ↩ 不再按到声纹那一行');
  eq(P.focused, undefined, 'i 也不进哪个框');
  P.key('j');
  ok(P.sel(), 'j 从头接着走');
  // 显示出来的全是「现在不在」时在框里按 ↩：也一样清掉（Mac 清单 p 先在插件页点过开关，那一行高亮着）
  P.input({ id: 'kbq', value: '录声纹' });
  P.key('Enter', { id: 'kbq' });
  has(P.sel(), '<div class="nm">声纹', '再跳到声纹那一行');
  const box2 = { id: 'kbq', value: '固定夏目位置' };
  P.input(box2);
  P.key('Enter', box2);
  eq(P.cur(), '语音与麦克风', '↩ 也不跳页');
  eq(P.sel(), null, '↩ 也清掉上一次的高亮');
  has(P.kbres.innerHTML, 'data-hit="0" class="at gone"', '↩ 选着那条现在不在的');
});

// 新 MBP M1 独立审查（11-30，#233 建议）：结果带着设置键 / 固定标识时只按它找行；找不到就算现在不在，不按名字落到同名的别的行
it('#157 搜索：结果认得设置键时只按键找行，那一行没了不按名字落到同名的另一行', () => {
  const P = boot();
  P.load(STATE);
  P.page('桌面陪伴');
  const box = { id: 'kbq', value: '回声消除' };
  P.input(box);
  same(firstHits(P, 1), ['回声消除 · 语音与麦克风']);
  // 不重算结果的局部更新（patch）里，回声消除换了个设置键、名字照旧：结果里记的还是 listen.aec
  const pages = JSON.parse(JSON.stringify(STATE.pages));
  for (const pg of pages) for (const g of pg.groups) for (const m of g.items) if (m.key === 'listen.aec') m.key = 'listen.aec2';
  P.settings.patch({ pages });
  has(P.page('语音与麦克风'), 'data-key="listen.aec2"', '页上是同名的另一行');
  P.page('桌面陪伴');
  P.key('Enter', box);
  eq(P.sel(), null, '不落到同名的 listen.aec2 那一行');
  has(P.kbres.innerHTML, '回声消除<span>现在不在', '结果改写成现在不在');
  // 没有设置键、也没有固定标识的单独画的行（语音缓存），照旧按名字找
  P.input({ id: 'kbq', value: '语音缓存' });
  P.key('Enter', { id: 'kbq' });
  eq(P.cur(), '聊天与问答');
  has(P.sel(), '<div class="nm">语音缓存', '按名字落到语音缓存那一行');
});

it('#157 搜索：Esc 收起搜索回到搜索前的那页，再按 Esc 才关面板（框里按 Esc 也一样）', () => {
  const P = boot();
  P.load(STATE);
  P.page('桌面陪伴');
  const box = { id: 'kbq', value: '检查更新' };
  P.input(box);
  P.key('Enter', box);
  eq(P.cur(), '系统与维护');
  P.posted.length = 0;
  P.key('Escape');
  eq(P.cur(), '桌面陪伴', '回到原页');
  eq(P.kbres.innerHTML, '', '结果收起');
  ok(!P.posted.some((m) => m.type === 'close'), '第一下不关面板');
  same(P.posted.at(-1), { type: 'page', p: PAGE['桌面陪伴'] }, '告诉 Lua 记下回到的页');
  P.key('Escape');
  same(P.posted.at(-1), { type: 'close' }, '再按 Esc 关面板');
  // 跳过去以后按 / 回到框里，再 Esc：也回原页
  P.page('桌面陪伴');
  P.input(box);
  P.key('Enter', box);
  eq(P.cur(), '系统与维护');
  P.key('/');
  P.key('Escape', { id: 'kbq', value: '检查更新' });
  eq(P.cur(), '桌面陪伴', '框里 Esc 回原页');
  // 搜了以后自己在目录里换了页：算用户选的页，Esc 只收起搜索
  P.input(box);
  P.key('Enter', box);
  P.page('聊天与问答');
  P.key('Escape');
  eq(P.cur(), '聊天与问答', '自己换过页就不回');
});

it('#157 搜索：框里 ↑ ↓ 在显示出来的结果里选，↩ 跳到选着的那条；n / N 只在显示出来的前 12 条里转', () => {
  const P = boot();
  P.load(STATE);
  const box = { id: 'kbq', value: '多久' };
  P.input(box);
  const total = +(/(\d+) 个对得上/.exec(P.kbres.innerHTML) || [])[1];
  ok(total > 12, '「多久」要多于 12 条，实际 ' + total);
  ok(P.key('ArrowDown', box).stopped, '↓ 不让光标在框里动');
  P.key('ArrowDown', box);
  has(P.kbres.innerHTML, 'data-hit="1" class="at"', '↓↓ 选着第 2 条');
  const [name, pg] = firstHits(P, 2)[1].split(' · ');
  P.key('Enter', box);
  eq(P.cur(), pg, '↩ 跳到选着的那条');
  has(P.sel(), name);
  P.input(box);
  P.key('ArrowUp', box);
  has(P.kbres.innerHTML, 'data-hit="11" class="at"', '↑ 从头上绕到显示出来的最后一条');
  P.input(box);
  P.key('Enter', box);
  const first = P.cur() + P.sel();
  for (let i = 0; i < 12; i++) {
    P.key('n');
    ok(/data-hit="\d+" class="at"/.test(P.kbres.innerHTML), `第 ${i + 1} 下 n 选着的还在显示出来的结果里`);
  }
  eq(P.cur() + P.sel(), first, 'n 12 下转回第一条');
  P.key('N');
  has(P.kbres.innerHTML, 'data-hit="11" class="at"', 'N 从第一条倒回第 12 条');
});

it('#157 搜索（#237）：名字和搜索词完全一样的排最前；同名的台词排在开关前面、结果里带小标题分得出；↩ 展开「她说的话」落到那一句', () => {
  const P = boot();
  P.load(STATE);
  P.page('桌面陪伴');
  const box = { id: 'kbq', value: '早上打招呼' };
  P.input(box);
  const hits = firstHits(P, 2);
  eq(hits[0], '早上打招呼 · 桌面陪伴 › 她说的话', '第一条是同名的台词');
  eq(hits[1], '早上打招呼 · 桌面陪伴 › 日常提醒、完成反馈与状态关注', '第二条是开关，同页同名，带上小标题分得出');
  ok(hits[0] !== hits[1], '两条看得出区别');
  P.key('Enter', box);
  eq(P.cur(), '桌面陪伴');
  has(P.main.innerHTML, 'data-act="linesToggle">收起', '展开了她说的话');
  has(P.sel(), 'data-line="greet.hello"', '选着那一句');
  // 验收提过的边角：「位置」第一条是名字就叫「位置」的那一行，不是常用叫法里带「位置」的走动
  P.input({ id: 'kbq', value: '位置' });
  eq(firstHits(P, 1)[0], '位置 · 外观与位置', '名字完全一样的排最前');
  P.key('Enter', { id: 'kbq' });
  has(P.sel(), 'data-key="natsume.mode"');
});

it('#157 搜索：常用叫法表按设置键 / 固定标识记，不按页名（页名以后要改）', () => {
  const m = /const FIND_WORDS = (\{[^]*?\n  \});/.exec(src);
  ok(m, 'settings.html 里该有 FIND_WORDS');
  const words = vm.runInNewContext('(' + m[1] + ')');
  const titles = new Set(STATE.pages.map((p) => p.title));
  for (const k of Object.keys(words)) ok(!titles.has(k), 'FIND_WORDS 的键不能是页名：' + k);
  for (const k of ['roam.enabled', 'listen.whisper', 'listen.vp', 'desktop.menu', 'update']) ok(k in words, '缺 ' + k);
});

// 12-01 新 MBP M1 测 #233 p 步：插件页点 natsume-roam 的「关」，插件真停了，但那一行没有竖条。
// Lua 把停了的插件排到最后（core.status 按起来的先后排，停了的没有先后），重画后按第几行找回，高亮落到了别的插件上，␣ 也会切到那个插件
it('#157：插件页点开关停用一个插件，Lua 把它排到最后，重画后高亮还在那一行，␣ 切的也是它', () => {
  const P = boot();
  const s = JSON.parse(JSON.stringify(STATE));
  const row = (name, state) => ({ name, state, core: false, about: '夏目 · ' + name });
  s.plugins = [{ name: 'launcher', state: '起了', core: true, about: '启动器与快捷操作' }, row('natsume-alarm', '起了'), row('natsume-roam', '起了'), row('natsume-desktop', '起了')];
  P.load(s);
  P.page('系统与维护');
  const r = P.main.querySelectorAll('.item').find((x) => x.html.includes('data-key="plugin:natsume-roam"'));
  ok(r, '插件页有 natsume-roam 那一行');
  (P.main.on.mousedown || []).forEach((f) => f({ target: { closest: () => r } }));   // 鼠标按在这一行的「关」上
  has(P.sel(), 'data-key="plugin:natsume-roam"', '按下时这一行高亮');
  P.click({ v: 'off' }, 'plugin:natsume-roam');
  same(P.posted.pop(), { type: 'plugin', name: 'natsume-roam', on: false });
  // Lua 停了它、push 回来：它排到最后
  s.plugins = [s.plugins[0], s.plugins[1], s.plugins[3], Object.assign(row('natsume-roam', '关了'), { reason: '本机关掉了' })];
  P.load(s);
  has(P.sel(), 'data-key="plugin:natsume-roam"', '重画后高亮还在 natsume-roam 那一行');
  ok(!P.sel().includes('plugin:natsume-desktop'), '不落到挪上来的 natsume-desktop');
  P.posted.length = 0;
  P.key(' ');
  same(P.posted, [{ type: 'plugin', name: 'natsume-roam', on: true }], '␣ 切回的是 natsume-roam');
});

// #270：重画后选着的那一行没了（停用插件、那一页的几行撤了；搜索落到的那一行不在了），哪一行都不选（kb.i = -1），
// 不按第几行落到别的行上，␣ ↩ i ⌃A 也不作用到哪一行。在 89421c3d 上这几条失败：那时找不到就退回按第几行。
const roamOff = () => {   // 走动插件停用：它声明的项都撤了（「家」挂在走动后面，跟着不在）
  const off = JSON.parse(JSON.stringify(STATE));
  for (const pg of off.pages) for (const g of pg.groups) g.items = g.items.filter((m) => !m.key.startsWith('roam.'));
  return off;
};
const pickRow = (P, text) => {   // 鼠标按在含 text 的那一行上（键盘从那行接着走）
  const r = P.main.querySelectorAll('.item').find((x) => x.html.includes(text));
  ok(r, '页上有 ' + text + ' 那一行');
  (P.main.on.mousedown || []).forEach((f) => f({ target: { closest: () => r } }));
  has(P.sel(), text, '按下时 ' + text + ' 那一行高亮');
};
const noEffect = (P, what) => {   // ␣ ↩ i ⌃A ⌃X 都不作用到哪一行
  P.posted.length = 0; P.focused = undefined;
  P.key(' '); P.key('Enter'); P.key('S- '); P.key('C-a'); P.key('C-x'); P.key('i');
  same(P.posted, [], what + '：␣ ↩ ⌃A ⌃X 不改任何设置');
  eq(P.focused, undefined, what + '：i、␣ 也不进哪个框');
};

it('#270：键盘选着「走动」那一行，停用走动插件、那一页的走动几行撤了：重画后哪一行都不选，␣ ↩ 不改任何设置', () => {
  const P = boot();
  P.load(STATE);
  P.page('外观与位置'); P.key('l');
  for (let n = 0; n < 40 && !(P.sel() || '').includes('data-key="roam.enabled"'); n++) P.key('j');
  has(P.sel(), 'data-key="roam.enabled"', '键盘选着走动那一行');
  P.load(roamOff());
  eq(P.cur(), '外观与位置', '还在这一页');
  ok(!P.main.innerHTML.includes('data-key="roam.enabled"'), '走动那一行撤了');
  eq(P.sel(), null, '没有行高亮（不落到挪上来的「气泡」那几行）');
  noEffect(P, '停用后');
  P.key('j');
  eq(P.sel(), P.main.querySelectorAll('.item')[0].html, '还在右边：j 从第一行接着走');
  // 再启用：走动几行回来，选着的第一行照旧是它
  const first = P.sel();
  P.load(STATE);
  eq(P.sel(), first, '再启用后第一行照旧高亮');
});

it('#270：搜索 ↩ 落到「走动」那一行，再停用走动插件：重画后哪一行都不选，␣ ↩ 不改任何设置', () => {
  const P = boot();
  P.load(STATE);
  const box = { id: 'kbq', value: '固定夏目位置' };
  P.input(box);
  P.key('Enter', box);
  eq(P.cur(), '外观与位置');
  has(P.sel(), 'data-key="roam.enabled"', '选着走动那一行');
  P.load(roamOff());
  eq(P.cur(), '外观与位置', '不跳页');
  eq(P.sel(), null, '没有行高亮');
  noEffect(P, '停用后');
});

it('#270：「她记得的事」后台整理多了、少了条目：「现在整理」那行和选着的那一条跟着走，那一条删了就哪一行都不选', () => {
  const P = boot();
  const s = JSON.parse(JSON.stringify(STATE));
  P.load(s);
  P.page('聊天与问答');
  P.click({ act: 'memToggle' });
  has(P.main.innerHTML, 'data-id="m2"', '展开了她记得的事');
  pickRow(P, 'data-act="chatRemember"');
  // 她整理出新的一条，排在最前：表格多一行，「现在整理」往下挪
  s.chat.items.unshift({ date: '11-08', id: 'm0', kind: 'fact', text: '（测试用）新整理的一条' });
  P.load(s);
  has(P.sel(), 'data-act="chatRemember"', '高亮还在「现在整理」那行，不落到 m2 那条（␣ 会删掉它）');
  pickRow(P, 'data-id="m2"');
  s.chat.items.shift();   // 上面那条没了：表格少一行
  P.load(s);
  has(P.sel(), 'data-id="m2"', '高亮跟着 m2 那条');
  s.chat.items.pop();     // m2 自己删了
  P.load(s);
  ok(!P.main.innerHTML.includes('data-id="m2"'), 'm2 那条没了');
  eq(P.sel(), null, '没有行高亮（不落到挪上来的「现在整理」那行）');
  noEffect(P, 'm2 删了以后');
  // 老文件里没有 id 的条目：认不出是哪一条，上面那条整理掉了也不留在原位（原位挪上来的是另一条，␣ 会删掉它）
  s.chat.items = [1, 2, 3].map((n) => ({ date: '11-0' + n, id: '', kind: 'fact', text: '（测试用）没有 id 的第 ' + n + ' 条' }));
  P.load(s);
  pickRow(P, 'data-forget="1" data-id=""');
  s.chat.items.shift();
  P.load(s);
  has(P.main.innerHTML, 'data-forget="1" data-id=""', '原位挪上来的是第 3 条');
  eq(P.sel(), null, '没有 id 的记忆条：不留在原位');
  noEffect(P, '没有 id 的那条上面少了一条以后');
});

// PRO-394：中文应用别名那张表的空行（名字还没填）没有身份：上面的行一行不差就留在原位；上面有行撤了就哪一行都不选
it('#270 / PRO-394：没有身份的表格行（中文应用别名里名字空着的行）：上面的行一行不差就留在原位；上面有行撤了就哪一行都不选', () => {
  const P = boot();
  const s = JSON.parse(JSON.stringify(STATE));
  s.launcher.alias.push({ name: '', words: '' }, { name: '', words: '' });   // 两条空行：上面撤了一行时，原位挪上来的是另一条同样没有身份的空行
  P.load(s);
  P.page('启动器与快捷操作');
  ok(/<tr data-tbl="la" data-rec="[^"]*"><td><input data-la="1"/.test(P.main.innerHTML), '名字空着的行不给 data-row');
  pickRow(P, 'data-la="1"');
  P.load(s);
  has(P.sel(), 'data-la="1"', '收到新状态、上面的行没变：照旧高亮这一行');
  const less = JSON.parse(JSON.stringify(s));   // 上面撤了一行（插件声明的项少了一个）
  // PRO-662 第 2 步：详细日志挪去了「系统与维护」，这里撤的是同页、在表上面的「汇率换算」
  for (const pg of less.pages) for (const g of pg.groups) g.items = g.items.filter((m) => m.key !== 'launcher.currency');
  P.load(less);
  ok(!P.main.innerHTML.includes('data-key="launcher.currency"'), '上面那一行撤了');
  has(P.main.innerHTML, 'data-la="2"', '第二条空行还在');
  eq(P.sel(), null, '没有行高亮（不落到挪上来的第二条空行）');
  noEffect(P, '上面撤了一行以后');
});

// 守护：选着的那一行还在，只是上面的行撤了、位置变了，高亮跟着它走，␣ 切的也是它
it('#270 守护：停用走动插件，选着的「气泡」那一行还在、位置往上挪了：高亮跟着它走，␣ 改的也是它', () => {
  const P = boot();
  P.load(STATE);
  P.page('外观与位置'); P.key('l');
  for (let n = 0; n < 40 && !(P.sel() || '').includes('data-key="bubble.hold"'); n++) P.key('j');
  has(P.sel(), 'data-key="bubble.hold"', '键盘选着气泡那一行');
  const before = P.main.querySelectorAll('.item').findIndex((x) => x.html.includes('data-key="bubble.hold"'));
  P.load(roamOff());
  const after = P.main.querySelectorAll('.item').findIndex((x) => x.html.includes('data-key="bubble.hold"'));
  ok(after >= 0 && after < before, '气泡那一行往上挪了');
  has(P.sel(), 'data-key="bubble.hold"', '高亮跟着气泡那一行');
  P.posted.length = 0; P.focused = undefined;
  P.key('C-a');
  ok(P.posted.length === 1 && P.posted[0].type === 'set' && P.posted[0].key === 'bubble.hold', '⌃A 改的是气泡那一项：' + JSON.stringify(P.posted));
});

// PRO-394：四张表（快捷指令、中文应用别名、预设提示词、应用别名）的行按这张表里的主键记身份，重画后跟着那一行走，那一行没了就哪一行都不选。
// 在 origin/dev b48d01ad 上这几条失败：那时表格行没有身份，上面少一行、多一行就不选（「跟着走」失败），删了自己就落到挪上来的下一条（「不选」失败）。
const TABLES = [
  { name: '快捷指令', page: '启动器与快捷操作', list: (s) => s.shortcuts, make: (k) => ({ say: k, do: { url: 'https://example.com/' + k }, reply: '' }), cell: (k) => `data-f="say" value="${k}"` },
  { name: '中文应用别名', page: '启动器与快捷操作', list: (s) => s.launcher.alias, make: (k) => ({ name: k, words: 'w' + k }), cell: (k) => `data-f="name" value="${k}"` },
  { name: '预设提示词', page: '聊天与问答', list: (s) => s.llm.presets, make: (k) => ({ say: k, hint: '（测试用）' + k }), cell: (k) => `data-f="say" value="${k}"` },
  { name: '应用别名', page: '启动器与快捷操作', list: (s) => s.apps, make: (k) => ({ name: k, aliases: [] }), cell: (k) => `data-app="${k}"` },
];
for (const t of TABLES) {
  it(`PRO-394：「${t.name}」表格行：上面删一条、多一条，高亮跟着选着的那条；它自己删了就哪一行都不选，␣ ↩ 不改任何设置`, () => {
    const P = boot();
    const s = JSON.parse(JSON.stringify(STATE));
    const list = t.list(s);
    list.splice(0, list.length, ...['甲', '乙', '丙'].map(t.make));
    P.load(s);
    P.page(t.page);
    pickRow(P, t.cell('乙'));
    list.shift();   // 上面那条删了：乙往上挪一行
    P.load(s);
    has(P.sel(), t.cell('乙'), '上面删了一条：高亮跟着乙');
    list.unshift(t.make('丁'));   // 上面多了一条：乙往下挪一行
    P.load(s);
    has(P.sel(), t.cell('乙'), '上面多了一条：高亮跟着乙');
    list.splice(list.findIndex((x) => (x.say || x.name) === '乙'), 1);   // 乙自己删了：丙挪到原位
    P.load(s);
    ok(!P.main.innerHTML.includes(t.cell('乙')), '乙那一行没了');
    eq(P.sel(), null, '没有行高亮（不落到挪上来的丙）');
    noEffect(P, '乙删了以后');
  });
}

it('PRO-394：应用别名那张表换了一个应用在原位（别的行一行不差）：不留在原位，哪一行都不选（应用名不能改，不是改名）', () => {
  const P = boot();
  const s = JSON.parse(JSON.stringify(STATE));
  P.load(s);
  P.page('启动器与快捷操作');
  pickRow(P, 'data-app="微信"');
  s.apps[1] = { name: 'QQ', aliases: [] };
  P.load(s);
  eq(P.sel(), null, '没有行高亮（不落到原位上的 QQ）');
  noEffect(P, '微信换成 QQ 以后');
});

// 守护：能改的表格里改了这一行的主键（「说」、应用名），身份变了，但还是这一行：留在原位不丢高亮；改别的格子身份不变，照旧跟着
it('PRO-394 守护：快捷指令改了「说」、中文应用别名改了应用名、空行填上名字：高亮留在这一行；改「回话」照旧跟着；重名的行不给身份', () => {
  const P = boot();
  const s = JSON.parse(JSON.stringify(STATE));
  s.shortcuts = ['甲', '乙', '丙'].map((k) => ({ say: k, do: { url: 'https://example.com/' + k }, reply: '' }));
  P.load(s);
  P.page('启动器与快捷操作');
  pickRow(P, 'value="乙"');
  P.change({ dataset: { sc: '1', f: 'say' }, value: '乙二' });   // 页面把这一行的新「说」发给 Lua，Lua 存好送回新状态
  same(P.posted.at(-1).value.map((x) => x.say), ['甲', '乙二', '丙'], '发出去的是改了名的表');
  s.shortcuts[1].say = '乙二';
  P.load(s);
  has(P.sel(), 'value="乙二"', '改了「说」：高亮留在这一行');
  P.change({ dataset: { sc: '1', f: 'reply' }, value: '好了' });
  s.shortcuts[1].reply = '好了';
  P.load(s);
  has(P.sel(), 'value="乙二"', '改了「回话」：高亮还在这一行');
  P.posted.length = 0;
  P.key(' ');
  has(P.focused, 'value="乙二"', '␣ 进的是这一行的框');
  s.shortcuts.push({ say: '丙', do: { url: '' }, reply: '' });   // 和丙重名
  P.load(s);
  ok(!P.main.innerHTML.includes('data-row="丙"'), '重名的两行都不给身份');
  has(P.main.innerHTML, 'data-row="乙二"', '不重名的行照旧有身份');

  const Q = boot();
  const q = JSON.parse(JSON.stringify(STATE));
  q.launcher.alias = [{ name: '哔哩哔哩', words: 'blbl' }, { name: '', words: '' }];   // 刚「加一条」的空行
  Q.load(q);
  Q.page('启动器与快捷操作');
  pickRow(Q, 'data-la="1" data-f="name" value=""');
  Q.change({ dataset: { la: '1', f: 'words' }, value: 'wyy' });   // 只填了别名：不存，Lua 不回话
  eq(Q.posted.filter((m) => m.key === 'launcher.appAlias').length, 0, '名字空着不存');
  Q.change({ dataset: { la: '1', f: 'name' }, value: '网易云音乐' });   // 名字也填了：存，Lua 送回新状态
  q.launcher.alias[1] = { name: '网易云音乐', words: 'wyy' };
  Q.load(q);
  has(Q.sel(), 'value="网易云音乐"', '空行填上名字：高亮留在这一行');
  Q.change({ dataset: { la: '1', f: 'name' }, value: '示例播放器' });
  q.launcher.alias[1].name = '示例播放器';
  Q.load(q);
  has(Q.sel(), 'value="示例播放器"', '再改应用名：高亮留在这一行');
});

// PRO-436：页面自己重画（不是 Lua 送来新状态：展开 / 收起、「全部忘掉」、加一条、搜应用、轮盘选格）之后，键盘高亮按身份画回去。
// 在 da856077（#344 的头）上这四条都失败：那时页面自己重画只换 innerHTML，旧行连同 .kb 一起没了，哪一行都不高亮；
// kb.i 还是原来的第几行，加一条、搜应用、展开 / 收起之后那已经是别的行，␣ ↩ 作用到看不见的那一行。
// 只照 kb.i 再画一遍也过不了：「不落到……」「noEffect」那几句就是防这个。
it('PRO-436：聊天页展开 / 收起「她记得的事」、「全部忘掉」点第一下和 4 秒后复原：高亮跟着原来那一行；那一行收起了就哪一行都不选', () => {
  const P = boot();
  P.load(STATE);
  P.page('聊天与问答');
  pickRow(P, 'data-act="memToggle"');
  P.click({ act: 'memToggle' });
  has(P.main.innerHTML, 'data-id="m2"', '展开了她记得的事');
  has(P.sel(), 'data-act="memToggle"', '展开后高亮还在「收起」那一行');
  // 「现在整理」那行在表格下面：收起它上挪两格、再展开又下挪两格。原来那个位置上换成了记忆条（␣ 是「删」）
  pickRow(P, 'data-act="chatRemember"');
  P.click({ act: 'memToggle' });
  ok(!P.main.innerHTML.includes('data-id="m2"'), '收起了');
  has(P.sel(), 'data-act="chatRemember"', '收起后高亮跟着「现在整理」那行');
  P.click({ act: 'memToggle' });
  has(P.sel(), 'data-act="chatRemember"', '再展开：高亮还跟着「现在整理」那行');
  ok(!P.sel().includes('data-forget'), '不落到原来那个位置上的记忆条');
  // 「全部忘掉」点第一下（按钮变红）、4 秒没点第二下复原，各重画一次
  pickRow(P, 'data-id="m2"');
  P.posted.length = 0;
  P.click({ act: 'forgetAll' });
  has(P.main.innerHTML, '再点一下，忘掉 2 条', '点了第一下');
  has(P.sel(), 'data-id="m2"', '点第一下后高亮还在 m2 那条');
  eq(P.timers.length, 1, '排了 4 秒后复原');
  same(P.delays, [4000], '排的是 4 秒');
  P.timers.splice(0).forEach((f) => f());
  ok(!P.main.innerHTML.includes('再点一下'), '4 秒后复原了');
  has(P.sel(), 'data-id="m2"', '复原那次重画后高亮还在 m2 那条');
  same(P.posted, [], '没点第二下：什么都不发');
  // 选着 m2 那条时收起：这一行没了，哪一行都不选（照原来第几行会落到「现在整理」那行，␣ 就按了它）
  P.click({ act: 'memToggle' });
  ok(!P.main.innerHTML.includes('data-id="m2"'), '又收起了');
  eq(P.sel(), null, '没有行高亮');
  noEffect(P, '选着的记忆条收起以后');
});

it('PRO-436：三张表点「加一条」：按钮那行被新的空行挤下去一格，高亮跟着「加一条」那行、不落到新加的空行上；␣ 按的也是「加一条」', () => {
  for (const [pg, act, attr] of [['启动器与快捷操作', 'addShortcut', 'sc'], ['聊天与问答', 'addPreset', 'preset'], ['启动器与快捷操作', 'addAlias', 'la']]) {
    const P = boot();
    P.load(STATE);
    P.page(pg);
    ok(!P.main.innerHTML.includes(`data-${attr}="1"`), pg + '：开始只有一条');
    pickRow(P, `data-act="${act}"`);
    P.click({ act });
    has(P.main.innerHTML, `data-${attr}="1"`, pg + '：多了一条空行');
    has(P.sel(), `data-act="${act}"`, pg + '：高亮还在「加一条」那行');
    ok(!P.sel().includes(`data-${attr}="1"`), pg + '：不落到新加的空行上');
    P.posted.length = 0; P.focused = undefined;
    P.key(' ');
    has(P.main.innerHTML, `data-${attr}="2"`, pg + '：␣ 按的是高亮着的「加一条」（又多一条）');
    has(P.sel(), `data-act="${act}"`, pg + '：高亮还在「加一条」那行');
    eq(P.focused, undefined, pg + '：␣ 没有进别的行的框');
    same(P.posted, [], pg + '：空行不存');
  }
});

it('PRO-436：应用别名页在搜索框里打字：选着搜索框那行就留在那行；选着的应用还在就跟着它走，被筛掉了就哪一行都不选', () => {
  const P = boot();
  const s = JSON.parse(JSON.stringify(STATE));
  s.apps = ['Alpha', 'Bob', 'Gamma', 'Delta'].map((name) => ({ name, aliases: [] }));
  P.load(s);
  P.page('启动器与快捷操作');
  const type = (q) => (P.main.on.input || []).forEach((f) => f({ target: { id: 'appq', type: 'text', value: q, dataset: {} } }));
  pickRow(P, 'id="appq"');   // 鼠标点进搜索框：选着的是搜索框那行
  type('a');
  ok(!P.main.innerHTML.includes('data-app="Bob"'), '筛掉了 Bob');
  has(P.sel(), 'id="appq"', '打字后高亮还在搜索框那行');
  type('');
  has(P.sel(), 'id="appq"', '清空后也还在');
  // 不经鼠标进的搜索框（Tab）：选着的还是某个应用
  pickRow(P, 'data-app="Gamma"');
  type('a');
  has(P.sel(), 'data-app="Gamma"', '上面的 Bob 筛掉了，Gamma 上挪一格：高亮跟着它');
  ok(!P.sel().includes('data-app="Delta"'), '不落到原来那个位置上的 Delta');
  type('del');
  ok(!P.main.innerHTML.includes('data-app="Gamma"'), 'Gamma 被筛掉了');
  has(P.main.innerHTML, 'data-app="Delta"', '剩下 Delta');
  eq(P.sel(), null, '没有行高亮（不落到 Delta 上）');
  noEffect(P, '选着的应用被筛掉以后');
  type('');
  has(P.main.innerHTML, 'data-app="Gamma"', '清空搜索，Gamma 回来了');
  eq(P.sel(), null, '不自己选回去');
});

// PRO-452（PRO-436 第二轮黑盒独立审查发现）：应用搜索框有焦点、把页面滚到底再打字，页面被拉回顶上。
// 第一版（b244f6d0）只在 input 回调里还原滚动，MBPM5 真 WKWebView 上照样回到 0：网页应用在这次按键里自己把光标滚进视口
// （第二轮实测：在 input 回调之后、下一帧之前）。第二版（f4726a72/f6530c40）每下按键从上一下夹过的位置起算，
// 筛到一屏放得下（只能停在 0）再清空就停在顶上（第二轮黑盒第 5、6 步）。这里的假框两头都滚：beforeinput 之后、input 之前滚一次，input 回调返回之后再滚一次；
// focus() 不带 preventScroll、setSelectionRange 也滚。scrollTop 照真 DOM 夹在 0 到内容高度之间。滚的位置是个模型，不担保和 WebKit 一样，真机看黑盒。
// 在 b244f6d0 上「打字」几段应失败（回调读到的已经是滚过的位置），在 f6530c40 上「筛到放得下再清空」「连打到 0 项再删回来」应失败，
// 在 44410dfa 上「选着搜索框那行筛到一项再删回来」应失败（停在搜索框刚好看得见的位置），在 4a9bdfdc 上全都应失败。
// 「Lua 送来新状态」只管没有行高亮的时候：选着某一行时 load 照旧滚到那一行（PRO-436 的规矩，项目协调 12-05 确认），这张卡不改
it('PRO-452：应用搜索框有焦点、页面滚到底再打字（连着打、筛短再清空、选没选着搜索框那行），或没有行高亮时 Lua 送来新状态：滚动位置不变', () => {
  const P = boot();
  const s = JSON.parse(JSON.stringify(STATE));
  s.apps = Array.from({ length: 40 }, (_, i) => ({ name: 'App' + i, aliases: [] }));
  P.load(s);
  P.page('启动器与快捷操作');
  P.viewH = 100;   // 一屏 10 行
  const rows = () => P.main.querySelectorAll('.item');
  const maxY = () => Math.max(0, rows().length * 10 - P.viewH);
  let y0 = 0;
  Object.defineProperty(P.main, 'scrollTop', { get: () => (y0 = Math.min(y0, maxY())),   // 页面变短就永久夹住，和真 DOM 一样
    set(v) { y0 = Math.max(0, Math.min(v, maxY())); } });
  const rowTop = () => rows().findIndex((x) => x.html.includes('id="appq"')) * 10;
  ok(rowTop() >= 0, '页上有搜索框那行');
  const jump = () => { P.main.scrollTop = rowTop() - P.viewH / 2; };   // 网页应用自己把框滚到眼前（居中，框在页顶附近就到了 0）
  const box = { tagName: 'INPUT', type: 'text', id: 'appq', value: '', dataset: {}, selectionStart: 0, selectionEnd: 0,
    focus(o) { if (!(o && o.preventScroll)) jump(); },
    setSelectionRange(a, b) { this.selectionStart = a; this.selectionEnd = b; jump(); } };
  P.document.activeElement = box;
  P.document.querySelector = (sel) => (sel === '#appq' ? box : null);
  // 按一下键：beforeinput → 网页应用滚 → 改字、input → 网页应用又滚；frame 为真就接着画下一帧
  const type = (q, frame = true) => {
    (P.main.on.beforeinput || []).forEach((f) => f({ target: box }));
    jump();
    box.value = q; box.selectionStart = box.selectionEnd = q.length;
    (P.main.on.input || []).forEach((f) => f({ target: box }));
    jump();
    if (frame) P.frames.splice(0).forEach((f) => f());
  };
  eq(P.sel(), null, '没有行高亮（不让 kbPaint 的滚动掺进来）');
  ok(rows().length > 20, '一屏放不下：' + rows().length + ' 行');
  const bottom = maxY();
  ok(bottom > rowTop() + 10, '滚到底时搜索框那行不在眼前');

  P.main.scrollTop = bottom;
  type('App');
  has(P.main.innerHTML, 'data-app="App0"', '「App」筛完还在');
  eq(box.value, 'App', '框里的字还在');
  eq(P.main.scrollTop, bottom, '打字后页面还在底部，没被拉回搜索框');

  // 连着打：上一下的还原还没画出来，下一下就来了
  P.main.scrollTop = bottom;
  type('App', false); type('Ap', false); type('A');
  eq(P.main.scrollTop, bottom, '连着打几个字，页面还在底部');

  // 筛短再清空：页面变短只能夹到新的页底；清空后回到原来的位置
  P.main.scrollTop = bottom;
  type('App3');
  ok(!P.main.innerHTML.includes('data-app="App0"'), '「App3」筛掉了 App0');
  const short = maxY();
  ok(short < bottom, '页面变短了：' + short + ' < ' + bottom);
  eq(P.main.scrollTop, short, '页面变短：停在新的页底');
  type('');
  has(P.main.innerHTML, 'data-app="App0"', '清空后列表回来了');
  eq(P.main.scrollTop, bottom, '清空后回到原来的页底');

  // 筛到只剩一项（真机上一屏放得下、只能停在 0）再一个个删回来（第二轮黑盒第 6 步 Safari）：回到原来的页底，不停在顶上
  P.main.scrollTop = bottom;
  type('App39');
  ok(maxY() < short, '只剩一项，页面更短：' + maxY());
  eq(P.main.scrollTop, maxY(), '只能停在新的页底');
  type('App3'); type('');
  eq(P.main.scrollTop, bottom, '一个个删回来，回到原来的页底');

  // 连着打到 0 项再一下下删光（第二轮黑盒第 5 步），中间不等下一帧
  P.main.scrollTop = bottom;
  type('A', false); type('Ax', false); type('Axy', false); type('Ax', false); type('A', false); type('');
  ok(!P.frames.length, '下一帧都画了');
  eq(P.main.scrollTop, bottom, '连打到 0 项再删光：回到原来的页底');

  // 用户自己滚过以后再打字：以用户滚到的位置为准
  P.main.scrollTop = bottom - 20;
  type('A');
  eq(P.main.scrollTop, bottom - 20, '用户自己滚到的位置');
  type('');
  eq(P.main.scrollTop, bottom - 20, '清空后也还在用户滚到的位置');

  // 没有行高亮时 Lua 送来新状态
  P.main.scrollTop = bottom;
  P.load(s);
  eq(P.main.scrollTop, bottom, 'Lua 送来新状态重画后也还在底部');

  // 鼠标点进搜索框（那一行高亮），再滚到底打字：黑盒复现的就是这条路
  pickRow(P, 'id="appq"');
  P.main.scrollTop = bottom;
  type('Ap');
  has(P.sel(), 'id="appq"', '高亮还在搜索框那行');
  eq(P.main.scrollTop, bottom, '选着搜索框那行时打字，页面也还在底部');

  // 选着搜索框那行，筛到只剩一项（页面短、搜索框在眼前）再一下下删回来（第三轮黑盒第 5、6、9 步：删到列表又能滚的那一下停在 116，删光也回不去）。
  // 每一下都看：页面短时停在当时的页底，删光回到原来的页底
  P.main.scrollTop = bottom;
  type('App39');
  has(P.sel(), 'id="appq"', '高亮还在搜索框那行');
  eq(P.main.scrollTop, maxY(), '只剩一项：停在新的页底');
  type('App3');
  eq(P.main.scrollTop, maxY(), '删回「App3」：停在这时的页底，不为搜索框那行往上滚');
  type('App');
  eq(P.main.scrollTop, bottom, '删回「App」：回到原来的页底');
  type('');
  eq(P.main.scrollTop, bottom, '删光：还在原来的页底');
  has(P.sel(), 'id="appq"', '高亮一直在搜索框那行');

  // 换页再回来：上一页记的「要停的位置」作废，以眼下为准（独立审查：短列表离开再回来，scrollTop 恰好等于上次设的值时会沿用旧的）
  P.main.scrollTop = bottom;
  type('App39');
  P.page('聊天与问答'); P.page('启动器与快捷操作');
  eq(P.main.scrollTop, 0, '换页回来在页顶');
  type('');
  eq(P.main.scrollTop, 0, '回来后删光：留在页顶，不跳到上一页时的页底');

  // 下一帧之前搜索框已经没焦点了（点了别处），就不再去设滚动位置
  P.main.scrollTop = bottom;
  type('A', false);
  P.document.activeElement = null;
  P.main.scrollTop = 0;
  P.frames.splice(0).forEach((f) => f());
  eq(P.main.scrollTop, 0, '搜索框没焦点了：下一帧不再拉回去');
});

it('PRO-436：快捷轮盘选格、「怎么配」、「看看她说的话」展开 / 收起：重画后高亮还在原来那一行；选着的台词收起了就哪一行都不选', () => {
  const P = boot();
  P.load(STATE);
  P.page('启动器与快捷操作'); P.key('l');
  for (let n = 0; n < 40 && !(P.sel() || '').startsWith('<div class="wkb'); n++) P.key('j');
  ok((P.sel() || '').startsWith('<div class="wkb'), 'j 走到轮盘那行');
  P.key('Enter', { dataset: { w: 'out:2' } });   // 焦点在格子上按 ↩：选中这一格，右边的编辑项跟着换
  has(P.main.innerHTML, '外圈第 3 格（键 3）', '选中了外圈第 3 格');
  ok((P.sel() || '').startsWith('<div class="wkb'), '选格重画后高亮还在轮盘那行');

  P.page('桌面陪伴');
  pickRow(P, 'data-act="focusHelp"');
  P.click({ act: 'focusHelp' });
  has(P.main.innerHTML, '允许运行脚本', '「怎么配」展开了');
  has(P.sel(), 'data-act="focusHelp"', '展开后高亮还在「专注」那一行');

  P.page('桌面陪伴');
  pickRow(P, 'data-act="linesToggle"');
  P.click({ act: 'linesToggle' });
  has(P.main.innerHTML, 'data-act="linesToggle">收起', '展开了她说的话');
  has(P.sel(), 'data-act="linesToggle"', '展开后高亮还在「收起」那一行');
  pickRow(P, 'data-find="line:back"');
  P.click({ act: 'linesToggle' });
  ok(!P.main.innerHTML.includes('data-find="line:back"'), '收起了');
  eq(P.sel(), null, '选着的那句台词收起了：没有行高亮');
  noEffect(P, '选着的台词收起以后');
  has(P.main.innerHTML, 'data-act="linesToggle">看看她说的话', '␣ ↩ 没有按到「看看她说的话」把它又展开');
});

// 黑盒退回（12-04 MBPM1 独立审查实测）：30 条快捷指令，键盘走到表底的「加一条」、按 ␣，新空行把按钮那行挤下去一格，
// 高亮还在那行（.kb 在），但整行出了视口、竖条看不见。在 e07fed90 上第一段失败（滚动位置不动）。
// 规则：页面自己重画前，选着的行整行在眼前的，重画后滚到刚好看得见；本来就不在眼前的不拉回来（Lua 送来新状态照旧会滚）
it('PRO-436（黑盒退回）：长表里按「加一条」，按钮那行被挤出视口：跟着滚到刚好看得见；选着的行本来不在眼前的，页面自己重画不拉回来', () => {
  const P = boot();
  const s = JSON.parse(JSON.stringify(STATE));
  s.shortcuts = Array.from({ length: 30 }, (_, i) => ({ say: '测试' + i, do: { url: 'https://example.com/' + i }, reply: '' }));
  P.load(s);
  P.page('启动器与快捷操作');
  P.viewH = 100;   // 一屏 10 行
  // PRO-662 第 2 步：快捷指令表不再是页上最后一张，「加一条」那行是第 n 行（从 0 数），用 j 一行一行走过去
  const n = P.main.querySelectorAll('.item').findIndex((x) => x.html.includes('data-act="addShortcut"')) + 1;
  ok(n > 10, '一屏放不下：「加一条」在第 ' + n + ' 行');
  P.key('l');
  for (let k = 0; k < 200 && !(P.sel() || '').includes('data-act="addShortcut"'); k++) P.key('j');
  has(P.sel(), 'data-act="addShortcut"', 'j 走到表底的「加一条」');
  eq(P.main.scrollTop, n * 10 - 100, '按钮那行贴着视口下缘、整行看得见');
  P.key(' ');
  has(P.main.innerHTML, 'data-sc="30"', '加了一条');
  has(P.sel(), 'data-act="addShortcut"', '高亮还在「加一条」那行');
  eq(P.main.scrollTop, n * 10 - 90, '按钮那行下移一格，页面跟着滚一格：整行还看得见');
  P.key(' ');
  eq(P.main.scrollTop, n * 10 - 80, '再加一条也跟着');

  // 被动的重画：选着「现在整理」那行，点「全部忘掉」第一下后把页面滚走，4 秒后复原那次重画不把页面拉回去
  const Q = boot();
  Q.load(STATE);
  Q.page('聊天与问答');
  Q.viewH = 50;    // 一屏 5 行
  // 鼠标点得到的行本来就在眼前：先把页面滚到这一行贴着视口下缘，再按下（PRO-662 起按下不再滚，见「右栏鼠标按下不滚动」那条）
  const at = Q.main.querySelectorAll('.item, tbody tr, .tools, .wkb').findIndex((x) => x.html.includes('data-act="chatRemember"'));
  Q.main.scrollTop = at * 10 - 40;
  const y = Q.main.scrollTop;
  ok(y > 0, '这一行在第一屏以下，滚过来才看得见');
  pickRow(Q, 'data-act="chatRemember"');
  eq(Q.main.scrollTop, y, '按下时页面不动');
  Q.click({ act: 'forgetAll' });
  eq(Q.main.scrollTop, y, '点第一下：这一行本来就看得见，页面不动');
  Q.main.scrollTop = 0;   // 滚到页顶，选着的行不在眼前了
  Q.timers.splice(0).forEach((f) => f());
  ok(!Q.main.innerHTML.includes('再点一下'), '4 秒后复原了');
  has(Q.sel(), 'data-act="chatRemember"', '高亮还在「现在整理」那行');
  eq(Q.main.scrollTop, 0, '页面没被拉回去');
  Q.load(STATE);
  eq(Q.main.scrollTop, y, 'Lua 送来新状态照旧滚到选着的行');
});

// PRO-394（Mac Studio 黑盒 da856077 独立审查「必须修」）：能改主键的三张表里，选着的那一行被换成了另一条（同一位置、主键网址回话都不同，
// 别的行一行不差），页面没发过这一行的修改：不是改名，哪一行都不选，␣ ↩ 不进那一行的框。在 da856077 上这几条失败：高亮跳到换进来的那条
const EDITABLE = [
  { name: '快捷指令', page: '启动器与快捷操作', list: (s) => s.shortcuts, make: (k) => ({ say: k, do: { url: 'https://example.com/' + k }, reply: '好的' + k }), cell: (k) => `data-f="say" value="${k}"`, field: { sc: '1', f: 'say' } },
  { name: '中文应用别名', page: '启动器与快捷操作', list: (s) => s.launcher.alias, make: (k) => ({ name: k, words: 'w' + k }), cell: (k) => `data-f="name" value="${k}"`, field: { la: '1', f: 'name' } },
  { name: '预设提示词', page: '聊天与问答', list: (s) => s.llm.presets, make: (k) => ({ say: k, hint: '（测试用）' + k }), cell: (k) => `data-f="say" value="${k}"`, field: { preset: '1', f: 'say' } },
];
for (const t of EDITABLE) {
  it(`PRO-394：「${t.name}」选着乙，Lua 送来的新状态里同一位置换成了丁（页面没改过乙）：哪一行都不选，␣ ↩ 不进丁的框`, () => {
    const P = boot();
    const s = JSON.parse(JSON.stringify(STATE));
    const list = t.list(s);
    list.splice(0, list.length, ...['甲', '乙', '丙'].map(t.make));
    P.load(s);
    P.page(t.page);
    pickRow(P, t.cell('乙'));
    list[1] = t.make('丁');
    P.load(s);
    has(P.main.innerHTML, t.cell('丁'), '丁在原位');
    eq(P.sel(), null, '没有行高亮（不落到换进来的丁）');
    noEffect(P, '乙换成丁以后');
  });
  it(`PRO-394：「${t.name}」页面把乙改名成乙二发出去，Lua 送回来的同一位置却是丁：不是这次改名，哪一行都不选`, () => {
    const P = boot();
    const s = JSON.parse(JSON.stringify(STATE));
    const list = t.list(s);
    list.splice(0, list.length, ...['甲', '乙', '丙'].map(t.make));
    P.load(s);
    P.page(t.page);
    pickRow(P, t.cell('乙'));
    P.change({ dataset: t.field, value: '乙二' });
    const back = JSON.parse(JSON.stringify(STATE));
    t.list(back).splice(0, t.list(back).length, ...['甲', '丁', '丙'].map(t.make));
    P.load(back);
    eq(P.sel(), null, '没有行高亮（丁不是发出去的乙二）');
    noEffect(P, '改名后送回来的是丁');
    t.list(back)[1] = t.make('戊');   // 再来一次整页重画：上一次的改名不留到这一次
    P.load(back);
    eq(P.sel(), null, '还是不选');
  });
  // PRO-459（PRO-394 独立审查 12-04 MBPM5 的建议）：回传的新主键唯一、对得上，别的格子却和发出去的不一样，也不是这次改名。
  // 在 c7f14e78 上失败：主键唯一时只比主键，高亮留在乙二上
  it(`PRO-459：「${t.name}」页面把乙改名成乙二发出去，Lua 送回来的乙二主键对得上、别的格子不一样：哪一行都不选`, () => {
    const P = boot();
    const s = JSON.parse(JSON.stringify(STATE));
    const list = t.list(s);
    list.splice(0, list.length, ...['甲', '乙', '丙'].map(t.make));
    P.load(s);
    P.page(t.page);
    pickRow(P, t.cell('乙'));
    P.change({ dataset: t.field, value: '乙二' });
    const back = JSON.parse(JSON.stringify(STATE));
    const other = t.make('替换');   // 网址、别名、提示是另一条的（/替换），主键改成乙二
    other[Object.keys(other)[0]] = '乙二';
    t.list(back).splice(0, t.list(back).length, t.make('甲'), other, t.make('丙'));
    P.load(back);
    has(P.main.innerHTML, 'data-row="乙二"', '回传的乙二主键唯一、有身份');
    eq(P.sel(), null, '没有行高亮（回传的乙二不是发出去的那条）');
    noEffect(P, '改名后送回来的乙二别的格子不一样');
  });
}

// PRO-394（MBP M1 黑盒 414a6bf6 独立审查「必须修」）：主键重名的行没有身份，「没有身份」对「没有身份」不能当成同一行，要比内容。
// 下面三组「不选」的用例在 414a6bf6 上都失败（高亮留在原位，落到换进来的那条上）；「守护」那组在旧代码上也过。
const DUP = [
  { ...EDITABLE[0], other: { sc: '1', f: 'reply' }, set: (x, v) => { x.reply = v; }, tag: (k, n) => ({ say: k, do: { url: 'https://example.com/' + n }, reply: '' }), mark: (n) => `value="https://example.com/${n}"` },
  { ...EDITABLE[1], other: { la: '1', f: 'words' }, set: (x, v) => { x.words = v; }, tag: (k, n) => ({ name: k, words: 'w' + n }), mark: (n) => `value="w${n}"` },
  { ...EDITABLE[2], other: { preset: '1', f: 'hint' }, set: (x, v) => { x.hint = v; }, tag: (k, n) => ({ say: k, hint: '（测试用）' + n }), mark: (n) => `value="（测试用）${n}"` },
];
for (const t of DUP) {
  const stateWith = (items) => {
    const s = JSON.parse(JSON.stringify(STATE));
    t.list(s).splice(0, t.list(s).length, ...items);
    return s;
  };
  const start = (items) => {
    const P = boot();
    const s = stateWith(items);
    P.load(s);
    P.page(t.page);
    return { P, s };
  };
  it(`PRO-394：「${t.name}」表里本来就有两条丁，页面把乙改名成乙二发出去，Lua 送回来的原位是又一条丁：哪一行都不选`, () => {
    const { P } = start([t.tag('甲', 1), t.tag('乙', 2), t.tag('丁', 3), t.tag('丁', 4)]);
    pickRow(P, t.cell('乙'));
    P.change({ dataset: t.field, value: '乙二' });
    P.load(stateWith([t.tag('甲', 1), t.tag('丁', 5), t.tag('丁', 3), t.tag('丁', 4)]));
    has(P.main.innerHTML, t.mark(5), '另一条丁在原位');
    eq(P.sel(), null, '没有行高亮（原位的丁不是发出去的乙二）');
    noEffect(P, '改名后原位送回来的是另一条丁');
  });
  it(`PRO-394：「${t.name}」选着重名的一条丁，同一位置换成了重名的戊（页面没改过）：哪一行都不选`, () => {
    const { P } = start([t.tag('甲', 1), t.tag('丁', 2), t.tag('丁', 3), t.tag('戊', 4)]);
    pickRow(P, t.mark(2));
    P.load(stateWith([t.tag('甲', 1), t.tag('戊', 5), t.tag('丁', 3), t.tag('戊', 4)]));
    eq(P.sel(), null, '没有行高亮（不落到换进来的戊）');
    noEffect(P, '丁换成戊以后');
  });
  it(`PRO-394：「${t.name}」选着重名的一条丁，同一位置换成了同名、内容不同的另一条：哪一行都不选`, () => {
    const { P } = start([t.tag('甲', 1), t.tag('丁', 2), t.tag('丁', 3)]);
    pickRow(P, t.mark(2));
    P.load(stateWith([t.tag('甲', 1), t.tag('丁', 6), t.tag('丁', 3)]));
    eq(P.sel(), null, '没有行高亮（不落到换进来的另一条丁）');
    noEffect(P, '丁换成另一条丁以后');
  });
  it(`PRO-394 守护：「${t.name}」重名的行内容没变照旧高亮；页面自己改它别的格子、把乙改名成已经重名的丁，高亮都留在这一行`, () => {
    const { P, s } = start([t.tag('甲', 1), t.tag('丁', 2), t.tag('丁', 3)]);
    pickRow(P, t.mark(2));
    P.load(s);
    has(P.sel(), t.mark(2), '内容没变：照旧高亮这一条');
    const v = 'x & "y" <z>';   // 带要转义的字
    P.change({ dataset: t.other, value: v });
    t.set(t.list(s)[1], v);
    P.load(s);
    has(P.sel(), 'x &amp; &quot;y&quot; &lt;z&gt;', '自己改了别的格子：还是这一行');

    const Q = start([t.tag('甲', 1), t.tag('乙', 2), t.tag('丁', 3), t.tag('丁', 4)]).P;
    pickRow(Q, t.cell('乙'));
    Q.change({ dataset: t.field, value: '丁' });
    Q.load(stateWith([t.tag('甲', 1), t.tag('丁', 2), t.tag('丁', 3), t.tag('丁', 4)]));
    has(Q.sel(), t.mark(2), '改成了重名的名字、送回来的就是发出去的这条：高亮留在这一行');
  });
}

// PRO-436（合回 dev 后补，12-04 项目协调定）：页面自己重画（redraw）和 load 共用 kbKeep，#344 后来加的「没有身份的表格行比内容」
// （90c0dfe0）也管着页面自己重画。上面 PRO-436 的用例选着的都是有身份的行，PRO-394 重名的用例只走 load，这条路两边都没测到。
// 这里的重画都不经过 Lua：Lua 的局部更新（patch）和「加一条」。在 dev（82269f45）上都失败：页面自己重画后哪一行都不高亮。
const ADD = { 快捷指令: 'addShortcut', 中文应用别名: 'addAlias', 预设提示词: 'addPreset' };   // 按表名记（PRO-662 第 2 步页名改了）
for (const t of DUP) {
  it(`PRO-436：「${t.name}」选着没有身份的表格行（重名的、刚加的空行）时页面自己重画：内容没变留在这一行；自己改了、已经发出去的也留在这一行`, () => {
    const attr = Object.keys(t.field)[0];   // sc / la / preset
    const s = JSON.parse(JSON.stringify(STATE));
    t.list(s).splice(0, t.list(s).length, t.tag('甲', 1), t.tag('丁', 2), t.tag('丁', 3));
    const P = boot();
    P.load(s);
    P.page(t.page);
    // 重名的行，内容没变
    pickRow(P, t.mark(2));
    ok(!P.sel().includes('data-row='), '重名的行没有身份');
    P.settings.patch({});
    has(P.sel(), t.mark(2), '页面自己重画：高亮还在这一条丁上');
    P.click({ act: ADD[t.name] });
    has(P.main.innerHTML, `data-${attr}="3"`, '表底多了一条空行');
    has(P.sel(), t.mark(2), '加一条：高亮还在这一条丁上');
    // 页面自己改了它别的格子、发给了 Lua，Lua 还没回话就又重画：是发出去的这一条（sentRow），留在这一行
    P.change({ dataset: t.other, value: '改过' });
    P.settings.patch({});
    has(P.sel(), 'value="改过"', '自己改了别的格子、还没等到 Lua 回话：高亮留在这一行');
    has(P.sel(), `data-${attr}="1"`, '还是第 2 行');
    // 刚加的空行
    pickRow(P, `data-${attr}="3"`);
    P.settings.patch({});
    has(P.sel(), `data-${attr}="3"`, '空行：页面自己重画后高亮还在这一行');
    P.click({ act: ADD[t.name] });
    has(P.main.innerHTML, `data-${attr}="4"`, '又多了一条空行');
    has(P.sel(), `data-${attr}="3"`, '下面又加了一条一样的空行：高亮不挪到新的那条上');
    P.focused = undefined;
    P.key(' ');
    has(P.focused, `data-${attr}="3"`, '␣ 进的是高亮着的这一行的框');
  });
}

// 已知行为（12-04 项目协调认可）：没有身份的表格行，内容改了却没发给 Lua（中文应用别名只填了一半不存），这时页面自己重画，
// 比内容对不上、又不是发出去的那条：哪一行都不选。只会让高亮消失，␣ ↩ 不会作用到别的行。合回 dev 之前（0a502576）这里留在原位
it('PRO-436 已知行为：「启动器」选着刚加的空行、只填了别名（不存、没发给 Lua）时页面自己重画：哪一行都不选，␣ ↩ 不作用到哪一行', () => {
  const P = boot();
  const s = JSON.parse(JSON.stringify(STATE));
  s.launcher.alias = [{ name: '哔哩哔哩', words: 'blbl' }, { name: '', words: '' }];
  P.load(s);
  P.page('启动器与快捷操作');
  pickRow(P, 'data-la="1" data-f="name" value=""');
  P.posted.length = 0;
  P.change({ dataset: { la: '1', f: 'words' }, value: 'wyy' });
  same(P.posted, [], '只填了别名：不存，什么都不发');
  P.settings.patch({});
  has(P.main.innerHTML, 'value="wyy"', '填的别名还在页面上');
  eq(P.sel(), null, '没有行高亮');
  noEffect(P, '只填了一半的空行在页面自己重画以后');
});

it('PRO-394：主键是 constructor、toString 这类和对象继承属性同名的，照样有身份（计数用 Map）', () => {
  const P = boot();
  const s = JSON.parse(JSON.stringify(STATE));
  s.shortcuts = ['constructor', 'toString', '__proto__'].map((k) => ({ say: k, do: { url: 'https://example.com/' }, reply: '' }));
  P.load(s);
  P.page('启动器与快捷操作');
  for (const k of ['constructor', 'toString', '__proto__']) has(P.main.innerHTML, `data-row="${k}"`, k + ' 有身份');
  pickRow(P, 'value="toString"');
  s.shortcuts.unshift({ say: '甲', do: { url: '' }, reply: '' });
  P.load(s);
  has(P.sel(), 'value="toString"', '上面多了一条：高亮跟着 toString');
});


it('识别建议（PRO-693）：「聊天与问答 › 聊天输入与回复朗读」有这个开关（PRO-662 第 2 步协调定）；Lua 要确认时那一项下面亮出「取消 / 打开」，各发对的消息；不问时没有', () => {
  const st = JSON.parse(JSON.stringify(STATE));
  const g = st.pages.find((x) => x.id === 'chat').groups.find((x) => x.id === 'chat.top');
  g.items.push({ key: 'listen.chatFix', kind: 'bool', label: '识别建议', value: false,
    help: '说完后把转写的字和最近几句对话发给 DeepSeek，找可能听错的字。你还没按发送就会发出去，选「只用本机」识别时也一样。按次收费，每段不到 1 分钱人民币。' });
  st.kinds['listen.chatFix'] = 'bool';
  const P = boot();
  P.load(st);
  let h = P.page('聊天与问答');
  has(h, '识别建议');
  has(h, '你还没按发送就会发出去');
  has(h, 'data-key="listen.chatFix"><button data-v="on" class="">开</button><button data-v="off" class="on">关</button>', '默认关');
  ok(!h.includes('chatFixYes'), '不问时不该有确认');
  P.click({ v: 'on' }, 'listen.chatFix');
  same(P.posted.pop(), { type: 'set', key: 'listen.chatFix', value: true }, '点「开」照常交给 Lua，确不确认由 Lua 定');
  st.listen.chatFixAsk = true;
  P.load(st);
  h = P.page('聊天与问答');
  has(h, '打开识别建议？');
  const at = h.indexOf('data-key="listen.chatFix"');
  ok(at > 0 && h.indexOf('打开识别建议？') > at, '确认在那一项下面');
  ok(h.indexOf('data-act="chatFixNo"') < h.indexOf('data-act="chatFixYes"'), '「取消」在前：键盘在这行按 ␣ / ↩ 是取消');
  P.click({ act: 'chatFixNo' });
  same(P.posted.pop(), { type: 'chatFixCancel' });
  P.click({ act: 'chatFixYes' });
  same(P.posted.pop(), { type: 'set', key: 'listen.chatFix', value: true, confirmed: true });
});

T.section('7 个一级入口（PRO-662 第 2 步）');

// 卡的正文那张表：一级入口和页内分组的顺序。小节（组里的一小节）和「高级」（折叠）不算一组
const TABLE = [
  ['外观与位置', ['显示、大小、窗口层级和落脚点', '闲逛与回家', '拖动、落座与躲边', '气泡、日常动作和细调', '动作预览']],
  ['语音与麦克风', ['录音设备、权限与录音方式', '识别引擎和本机模型', '唤醒与声纹', '听写、语音确认与语音库']],
  ['聊天与问答', ['聊天输入与回复朗读', '称呼、记忆和隐私', '问答、保存位置和预设', '模型细调']],
  ['桌面陪伴', ['陪伴强度和静音场景', '应用例外', '日常提醒、完成反馈与状态关注', '台词']],
  ['启动器与快捷操作', ['启动热键', '右键轮盘与菜单栏', '语音快捷指令', '应用别名、剪贴板与网页应用']],
  ['时间与提醒', ['计时、闹钟和日历', '提醒方式与语音加入']],
  ['系统与维护', ['更新、同步和运行状态', '插件', '服务密钥、文件和日志']],
];
it('目录（PRO-662 第 2 步）：7 个入口、页内分组和顺序照卡的正文；画出来的小标题也是这个顺序；「高级」都折叠', () => {
  same(DIR.page.map((p) => p.name), TABLE.map((x) => x[0]), '一级入口');
  for (const [title, groups] of TABLE) {
    const p = DIR.page.find((x) => x.name === title);
    same(p.group.filter((g) => !g.section && g.name !== '高级').map((g) => g.name), groups, title + ' 的分组');
    for (const g of p.group) if (g.name === '高级') eq(g.collapsed, true, g.id + '：「高级」默认折叠');
  }
  const P = boot();
  P.load(STATE);
  same(P.pages(), TABLE.map((x) => x[0]), '目录里的页');
  // 夹具是 11-07 的真状态，有的组里的项那时还没有（比如计时那几项）：这样的组画不出来，小标题也不出；画出来的照表里的顺序
  const shown = (g) => g.items.length > 0 || g.entries.some((e) => e.block && !e.jump);
  for (const [title, groups] of TABLE) {
    const h = P.page(title);
    const fg = STATE.pages.find((x) => x.title === title).groups;
    const want = groups.filter((name) => name !== '模型细调' && fg.some((g) => g.name === name && shown(g)));   // 模型细调整组折叠，只有「展开」那一行
    ok(want.length >= 1, title + ' 至少画出一组');
    const at = want.map((g) => h.indexOf(`">${g}`));
    ok(at.every((x, i) => x > 0 && (i === 0 || x > at[i - 1])), title + ' 的小标题顺序：' + want.map((g, i) => g + '@' + at[i]).join(' '));
  }
});

it('「高级」（PRO-662 第 2 步）：默认收着，只露一行列出前几项；鼠标点、键盘 ␣ 展开和收起；一项都没有的不露这一行', () => {
  const P = boot();
  P.load(STATE);
  let h = P.page('外观与位置');
  ok(!h.includes('data-key="roam.fast"'), '默认收着');
  has(h, 'data-act="adv:roam.tune">展开');
  has(h, '<div class="nm">高级<small>中等距离快走</small>', '收着时列出里面的项');
  P.click({ act: 'adv:roam.tune' });
  h = P.main.innerHTML;
  has(h, 'data-key="roam.fast"', '点了展开');
  has(h, 'data-act="adv:roam.tune">收起');
  ok(h.indexOf('data-act="adv:roam.tune"') < h.indexOf('data-key="roam.fast"'), '展开的行在「高级」那一行下面');
  P.click({ act: 'adv:roam.tune' });
  ok(!P.main.innerHTML.includes('data-key="roam.fast"'), '再点收起');
  same(P.posted.filter((m) => m.type && m.type.startsWith('adv')), [], '展开收起不发给 Lua');
  // 键盘：走到「高级」那一行，␣ 展开，↩ 收起
  P.key('l');
  for (let n = 0; n < 60 && !(P.sel() || '').includes('data-act="adv:roam.tune"'); n++) P.key('j');
  has(P.sel(), 'data-act="adv:roam.tune"', '键盘走到「高级」那一行');
  P.key(' ');
  has(P.main.innerHTML, 'data-key="roam.fast"', '␣ 展开');
  has(P.sel(), 'data-act="adv:roam.tune"', '展开后高亮还在那一行');
  P.key('Enter');
  ok(!P.main.innerHTML.includes('data-key="roam.fast"'), '↩ 收起');
  // 夹具里「记忆」的高级两项都没声明：不露「高级」那一行
  ok(!P.page('聊天与问答').includes('data-act="adv:chat.memory.adv"'), '空的「高级」不出');
});

it('「高级」（PRO-662 第 2 步）搜索：搜到收着的项，↩ 先展开再落到那一行；单独画的行（语音缓存）也一样', () => {
  const P = boot();
  P.load(STATE);
  P.page('桌面陪伴');
  const box = { id: 'kbq', value: '中等距离快走' };
  P.input(box);
  same(firstHits(P, 1), ['中等距离快走 · 外观与位置']);
  P.key('Enter', box);
  eq(P.cur(), '外观与位置');
  has(P.main.innerHTML, 'data-act="adv:roam.tune">收起', '自动展开了');
  has(P.sel(), 'data-key="roam.fast"', '落到那一行');
  P.key('Escape');
  eq(P.cur(), '桌面陪伴', 'Esc 收起搜索回原页');
  const box2 = { id: 'kbq', value: '语音缓存' };
  P.input(box2);
  P.key('Enter', box2);
  eq(P.cur(), '聊天与问答');
  has(P.main.innerHTML, 'data-act="adv:voice.tail">收起', '全局声音的「高级」展开了');
  has(P.sel(), '<div class="nm">语音缓存');
});

it('跳转（PRO-662 第 2 步）：「外观与位置」「桌面陪伴」各有一行去「聊天与问答 › 全局声音」；点了过去、页顶给「回到」，点它或 Esc 回原页、落回跳转那一行；自己换页后不再给', () => {
  const P = boot();
  P.load(STATE);
  let h = P.page('外观与位置');
  has(h, 'data-act="jump:look.voice">去「聊天与问答 › 全局声音」');
  has(P.page('桌面陪伴'), 'data-act="jump:desk.voice">去「聊天与问答 › 全局声音」');
  has(P.page('聊天与问答'), 'data-act="jump:chat.mic">去「语音与麦克风 › 录音设备、权限与录音方式」', '聊天跳到录音与识别');
  has(P.page('语音与麦克风'), 'data-act="jump:listen.apps">去「启动器与快捷操作 › 应用别名、剪贴板与网页应用」');
  // 鼠标点
  P.page('外观与位置'); P.posted.length = 0;
  P.click({ act: 'jump:look.voice' });
  eq(P.cur(), '聊天与问答', '跳过去');
  same(P.posted.filter((m) => m.type === 'page'), [{ type: 'page', p: 'chat' }], '告诉 Lua 记下这页');
  h = P.main.innerHTML;
  has(h, 'data-act="jumpBack">回到「外观与位置」');
  has(h, '<div class="grp sub" data-grp="voice.main">全局声音', '去的那一组是小节，写清全局');
  has(h, 'data-key="natsume.muted"'); has(h, '全局：她所有说话都管');
  ok(h.indexOf('data-key="natsume.chatRead"') < h.indexOf('data-key="natsume.muted"'), '聊天朗读和全局出声分开，聊天朗读在前');
  P.click({ act: 'jumpBack' });
  eq(P.cur(), '外观与位置', '回到原页');
  has(P.sel(), 'data-find="jump:look.voice"', '落回跳转那一行');
  ok(!P.main.innerHTML.includes('jumpBack'), '回来后没有「回到」');
  // 键盘：在跳转那一行按 ↩，Esc 回来；再 Esc 才关面板
  P.key('Enter');
  eq(P.cur(), '聊天与问答', '键盘 ↩ 跳过去');
  P.posted.length = 0;
  P.key('Escape');
  eq(P.cur(), '外观与位置', 'Esc 回原页');
  ok(!P.posted.some((m) => m.type === 'close'), '这一下 Esc 不关面板');
  P.key('Escape');
  same(P.posted.at(-1), { type: 'close' }, '再 Esc 才关');
  // 跳过去以后自己在目录里换页：「回到」作废
  P.click({ act: 'jump:look.voice' });
  P.page('桌面陪伴'); P.page('聊天与问答');
  ok(!P.main.innerHTML.includes('jumpBack'), '自己换过页就不给「回到」');
});

// ---- PRO-662 黑盒退回（【黑盒回报 · MBPM1 · 3bdbbf6a】）
// 第 6、7 步：「录音与识别」「应用别名」「高级」那一行被右栏底边切掉一半时，鼠标第一下点按钮只高亮了那一行。
// 右栏的 mousedown 把那一行整行滚进来，按下和松手之间按钮挪了位置，松手时指针下已不是按钮，click 落不到按钮上。
// 假 DOM 判不了 click 落在哪，这里看按下时右栏滚没滚：滚了就是那个毛病。
it('PRO-662 黑盒退回：右栏鼠标按下不滚动；「录音与识别」「应用别名」「高级」那一行半露在底边时，按下不挪、点得到按钮', () => {
  const P = boot();
  P.load(STATE);
  const cases = [
    ['聊天与问答', 'data-act="jump:chat.mic"', () => { eq(P.cur(), '语音与麦克风', '「录音与识别」跳过去'); has(P.main.innerHTML, 'data-act="jumpBack">回到「聊天与问答」'); }],
    ['语音与麦克风', 'data-act="jump:listen.apps"', () => { eq(P.cur(), '启动器与快捷操作', '「应用别名」跳过去'); has(P.main.innerHTML, 'data-act="jumpBack">回到「语音与麦克风」'); }],
    ['外观与位置', 'data-act="adv:roam.tune"', () => has(P.main.innerHTML, 'data-act="adv:roam.tune">收起', '「高级」展开了')],
  ];
  for (const [pg, text, then] of cases) {
    P.viewH = 1e9;
    P.page(pg);
    const all = P.main.querySelectorAll('.item, tbody tr, .tools, .wkb');
    const i = all.findIndex((x) => x.html.includes(text));
    ok(i >= 0, pg + ' 上有 ' + text + ' 那一行');
    P.viewH = i * 10 + 5; P.main.scrollTop = 0;   // 每行 10 高：这一行上半截露着，下半截被右栏底边切掉
    (P.main.on.mousedown || []).forEach((f) => f({ target: { closest: () => all[i] } }));
    has(P.sel() || '', text, pg + '：按下时这一行高亮（键盘从这行接着走）');
    eq(P.main.scrollTop, 0, pg + '：按下时右栏不滚（滚了松手就不在按钮上）');
    P.click({ act: text.slice(10, -1) });
    then();
  }
  P.viewH = 1e9;
});

// 第 10 步：鼠标点了目录，真 WKWebView 里焦点留在那个目录链接上（side 的 click 里 a.on.focus()），之后的按键都发给它。
// 用 l、j 走到右栏一行再按 ␣，␣ 先被当成「按这个目录链接」，切不了聊天朗读、进不了模型下拉框、换不了识别；↩ 也进不了右栏。
// navFocus：给目录的当前页链接一个会改 document.activeElement 的假元素，按键的 target 取 activeElement（和真 DOM 一样）。
function navFocus(P) {
  const doc = P.document;
  const link = {
    id: '', dataset: {},
    closest: (s) => (s === '#side' || s.includes('a[href]') ? link : null),
    matches: (s) => s.split(',').some((x) => x.trim() === 'a[data-page]'),
    click() { link.clicks = (link.clicks || 0) + 1; },
    focus() { doc.activeElement = link; },
    blur() { if (doc.activeElement === link) doc.activeElement = null; },
  };
  P.side.querySelector = (sel) => (sel === 'a.on' ? Object.assign(link, { dataset: { page: PAGE[P.cur()] } }) : null);
  return { link, key: (k) => P.key(k, doc.activeElement || {}) };
}
const walkTo = (P, key, text) => {
  for (let n = 0; n < 80 && !(P.sel() || '').includes(text); n++) key('j');
  has(P.sel() || '', text, '键盘走到 ' + text + ' 那一行');
};

it('PRO-662 黑盒退回：鼠标点了目录（焦点留在目录链接上），l、j 进右栏后 ␣ 作用于右栏选着的行：聊天朗读切换、模型下拉框拿到焦点、识别换值', () => {
  const P = boot();
  P.load(STATE);
  const { link, key } = navFocus(P);
  P.page('聊天与问答');
  eq(P.document.activeElement, link, '点目录后焦点在目录链接上（真 WKWebView 一样）');
  key('l');
  walkTo(P, key, 'data-key="natsume.chatRead"');
  P.posted.length = 0;
  key(' ');
  ok(P.posted.some((m) => m.key === 'natsume.chatRead'), '␣ 切了聊天朗读：' + JSON.stringify(P.posted));
  walkTo(P, key, 'data-key="ask.model"');
  P.focused = undefined;
  key(' ');
  has(P.focused || '', 'data-key="ask.model"', '␣ 把焦点交给模型下拉框');
  P.page('语音与麦克风');
  key('l');
  walkTo(P, key, 'data-key="listen.asr"');
  P.posted.length = 0;
  key(' ');
  ok(P.posted.some((m) => m.type === 'set' && m.key === 'listen.asr'), '␣ 换了识别：' + JSON.stringify(P.posted));
  eq(link.clicks || 0, 0, '␣ 没去按目录链接');
});

it('PRO-662 黑盒退回：鼠标点了目录、再鼠标点右栏一行，␣ 作用于那一行；目录链接有焦点时 ↩ 也照样进右栏', () => {
  const P = boot();
  P.load(STATE);
  const { key } = navFocus(P);
  P.page('聊天与问答');
  const r = P.main.querySelectorAll('.item').find((x) => x.html.includes('data-key="natsume.chatRead"'));
  (P.main.on.mousedown || []).forEach((f) => f({ target: { closest: () => r } }));
  P.posted.length = 0;
  key(' ');
  ok(P.posted.some((m) => m.key === 'natsume.chatRead'), '␣ 切了鼠标按过的那一行：' + JSON.stringify(P.posted));
  P.page('外观与位置');
  key('Enter');
  eq(P.cur(), '外观与位置', '还在这一页');
  ok(P.sel(), '↩ 进了右栏，有一行高亮');
});

it('PRO-662 黑盒退回：鼠标点了目录、再点「她的声音」跳过去，gg 走到「回到」那一行按 ↩ 回原页（回车作用于当前选着的行，不是目录链接）', () => {
  const P = boot();
  P.load(STATE);
  const { link, key } = navFocus(P);
  P.page('外观与位置');
  P.click({ act: 'jump:look.voice' });
  eq(P.cur(), '聊天与问答', '跳过去');
  key('g'); key('g');
  has(P.sel() || '', 'data-find="jumpBack"', 'gg 到页顶「回到」那一行');
  key('Enter');
  eq(P.cur(), '外观与位置', '↩ 回到原页');
  eq(link.clicks || 0, 0, '↩ 没去按目录链接');
});

// ---- PRO-662 独立审查补的对账：前面几条对的是夹具和目录的元数据，这里对最后画出来的页面
it('PRO-662 对账：「高级」全展开后，夹具里每个设置项都画出了控件，恰好在一页的一行里，就是夹具说的那页', () => {
  const P = boot();
  P.load(STATE);
  const rowsOfKey = {};   // 设置键 → 画出它的行（页名）
  for (const t of P.pages()) {
    P.page(t);
    for (const m of [...P.main.innerHTML.matchAll(/data-act="(adv:[^"]+)">展开/g)]) P.click({ act: m[1] });
    for (const r of P.main.querySelectorAll('.item, tbody tr, .tools, .wkb')) {
      for (const k of new Set([...r.html.matchAll(/data-key="([^"]+)"/g)].map((m) => m[1]))) (rowsOfKey[k] = rowsOfKey[k] || []).push(t);
    }
  }
  const miss = [], dup = [], wrong = [];
  for (const pg of STATE.pages) for (const g of pg.groups) for (const m of g.items) {
    const at = rowsOfKey[m.key] || [];
    if (!at.length) miss.push(m.key);
    else if (at.length > 1) dup.push(m.key + '@' + at.join('/'));
    else if (at[0] !== pg.title) wrong.push(m.key + '@' + at[0] + '（夹具在 ' + pg.title + '）');
  }
  same(miss, [], '声明了、页面上没画出控件的设置项');
  same(dup, [], '画在不止一行里的设置项');
  same(wrong, [], '画到别的页的设置项');
});

// 目录认领了一个块、页面却画不出东西（blockHtml 漏了 case，或者 case 写错了返回空），上面那条和「页面认的块和目录里的块不多不少」都拦不住：
// 每个块单独放进一页一组里画，组画不出来（连小标题都不出）就是那一块没东西。
// 只在有状态时才出的块，夹具（11-07 的真状态）里没有那份状态的，这里补一份最小的：本机语音环境、Whisper 模型、实际录音方式、识别建议的确认。
// 「怎么配」说明（desktop.focusHelp）是点了「怎么配」才展开的，页面自己的开关，不算漏画，跳过
const BLOCK_MAY_EMPTY = new Set(['desktop.focusHelp']);
it('PRO-662 对账：目录里每个块单独画都画得出东西（点了才展开的「怎么配」除外）', () => {
  const empty = [];
  for (const b of Object.keys(DIR.blocks)) {
    if (DIR.blocks[b].jump || BLOCK_MAY_EMPTY.has(b)) continue;
    const s = JSON.parse(JSON.stringify(STATE));
    s.listen = Object.assign({ env: { items: [] }, whisper: { state: 'ready' }, aecStatus: { recorder: '未录音', text: '' }, chatFixAsk: true }, s.listen);
    s.pages = [{ id: 't', title: '试一页', note: '', groups: [{ id: 't.a', name: '甲组', items: [], entries: [{ block: b }] }] }];
    s.page = 't';
    const P = boot();
    P.load(s);
    if (!P.page('t').includes('data-grp="t.a"')) empty.push(b);
  }
  same(empty, [], '画不出东西的块');
});

it('应用别名（PRO-662 第 2 步）：入口统一在「启动器与快捷操作」，同一页上分得出启动器搜索用的和语音识别用的两张表', () => {
  const P = boot();
  P.load(STATE);
  const h = P.page('启动器与快捷操作');
  const a = h.indexOf('启动器搜索用的中文别名'), b = h.indexOf('语音识别用的应用别名');
  ok(a > 0 && b > a, '两张表各有小标题，启动器的在前：' + a + ' ' + b);
  ok(h.indexOf('data-act="addAlias"') > a && h.indexOf('data-act="addAlias"') < b, '中文别名表在上面那一段');
  ok(h.indexOf('id="appq"') > b, '语音识别用的表在下面那一段');
  for (const t of P.pages()) if (t !== '启动器与快捷操作') ok(!P.page(t).includes('id="appq"') && !P.page(t).includes('data-act="addAlias"'), t + ' 上不该再有别名表');
});

it('验收要点 4（PRO-662）：六项从目录和搜索都到同一行；搜索 ↩ 过去以后 Esc 回原页', () => {
  const P = boot();
  const s = JSON.parse(JSON.stringify(STATE));
  s.listen.whisper = { state: 'missing', text: 'Whisper 模型未下载，可先使用 SenseVoice' };
  P.load(s);
  for (const [q, title, mark] of [
    ['固定夏目位置', '外观与位置', 'data-key="roam.enabled"'],
    ['下载 Whisper', '语音与麦克风', '<div class="nm">本机 Whisper 模型'],
    ['录声纹', '语音与麦克风', '<div class="nm">声纹'],
    ['关聊天朗读', '聊天与问答', 'data-key="natsume.chatRead"'],
    ['改右键轮盘', '启动器与快捷操作', 'class="wkb"'],
    ['检查更新', '系统与维护', '<div class="nm">更新'],
  ]) {
    has(P.page(title), mark, q + '：目录点「' + title + '」就看得到');
    const from = title === '时间与提醒' ? '桌面陪伴' : '时间与提醒';
    P.page(from);
    const box = { id: 'kbq', value: q };
    P.input(box);
    P.key('Enter', box);
    eq(P.cur(), title, q + '：搜索落到同一页');
    has(P.sel() || '', mark, q + '：落到那一行');
    P.key('Escape');
    eq(P.cur(), from, q + '：Esc 回原页');
  }
});

T.section('动作预览（PRO-671）');

// 「动作预览」页：Lua 的 previewState() 给的样子（natsume.preview.list / status + 这台记的慢放、循环）
function previewState(pv) {
  const s = JSON.parse(JSON.stringify(STATE));
  s.preview = Object.assign({
    list: { total: 4, groups: [
      { name: '姿势', note: '进入 → 停住 → 退出', clips: [
        { name: '姿势.候命.停住', short: '候命 · 停住', ms: 1000, loop: true, wired: true },
        { name: '姿势.托腮.进入', short: '托腮 · 进入', ms: 900, loop: false, wired: false }] },
      { name: '动作', note: '一次性的小动作', clips: [
        { name: '动作.点头', short: '点头', ms: 1200, loop: false, wired: true },
        { name: '动作.未登记', short: '未登记', ms: 800, loop: false, wired: false }] }] },
    status: { loop: false }, speed: 1, loop: false,
  }, pv || {});
  return s;
}

it('动作预览页：按组列出全部段（名字、全名、时长），没接进日常的标「未接入」，总数和未接入数照 Lua 给的', () => {
  const P = boot();
  P.load(previewState());
  ok(P.page('外观与位置').includes('class="pvbar"'), '「外观与位置」页末有动作预览');
  const h = P.page('外观与位置');
  has(h, '动作包里一共 4 段，2 段还没接进日常');
  has(h, '姿势 <span>· 2 段 · 1 段未接入');
  has(h, '动作.点头 · 1.2 秒');
  has(h, '姿势.候命.停住 · 1.0 秒 · 本身循环');
  eq((h.match(/未接入<\/span>/g) || []).length, 2, '两段标未接入');
  eq((h.match(/data-preview="/g) || []).length, 4, '每段一个播');
  has(h, 'data-preview="动作.未登记"');
  has(h, 'class="pvbar"', '慢放、循环、停止那一栏钉在顶上');
  ok(!/undefined|NaN|\[object Object\]/.test(h.replace(/data-[a-z-]+="[^"]*"/g, '')), '没有 undefined / NaN');
});

it('动作预览页：点「播」发 play；慢放三档发数字、循环发 true / false；停止发 stop', () => {
  const P = boot();
  P.load(previewState());
  P.page('外观与位置'); P.posted.length = 0;
  P.click({ preview: '动作.未登记' });
  same(P.posted.pop(), { type: 'preview', act: 'play', name: '动作.未登记' });
  P.click({ v: '0.25' }, 'preview:speed');
  same(P.posted.pop(), { type: 'preview', act: 'speed', v: 0.25 });
  P.click({ v: '0.5' }, 'preview:speed');
  same(P.posted.pop(), { type: 'preview', act: 'speed', v: 0.5 });
  P.click({ v: 'on' }, 'preview:loop');
  same(P.posted.pop(), { type: 'preview', act: 'loop', v: true });
  P.click({ v: 'off' }, 'preview:loop');
  same(P.posted.pop(), { type: 'preview', act: 'loop', v: false });
  P.click({ act: 'previewStop' });
  same(P.posted.pop(), { type: 'preview', act: 'stop' });
});

it('动作预览页：循环播放中顶栏有显眼的停止按钮、写着倍速和循环，那一行换成「在播」+ 停；这台记的慢放档亮着', () => {
  const P = boot();
  P.load(previewState({ status: { playing: '动作.点头', state: 'playing', speed: 0.5, loop: true }, speed: 0.5, loop: true }));
  const h = P.page('外观与位置');
  has(h, '在播「点头」 · 0.5× · 循环');
  has(h, 'class="btn stop" data-act="previewStop">停止');
  eq((h.match(/data-preview="/g) || []).length, 3, '在播的那段不再显示「播」');
  has(h, 'data-v="0.5" class="on"', '0.5× 那档亮着');
});

it('动作预览页：没播成的原因、播完了、夏目本体没起来、还没拿到段表，各有一行字', () => {
  let P = boot();
  P.load(previewState({ msg: '被拎着' }));
  has(P.page('外观与位置'), '没播：被拎着');
  P = boot();
  P.load(previewState({ status: { loop: false, last: { name: '动作.点头', state: 'no', why: '还没坐稳' } } }));
  has(P.page('外观与位置'), '没播「点头」：还没坐稳');
  P = boot();
  P.load(previewState({ status: { loop: false, last: { name: '姿势.托腮.进入', state: 'done' } } }));
  has(P.page('外观与位置'), '播完了「托腮 · 进入」');
  P = boot();
  P.load(previewState({ list: null, why: '渲染器或动作引擎没就绪' }));
  has(P.page('外观与位置'), '渲染器或动作引擎没就绪');
  P = boot();
  const s = previewState(); s.preview = null;
  P.load(s);
  has(P.page('外观与位置'), '夏目本体没起来');
});

// ---- PRO-662 验收退回（【验收未通过 · 6666724e】）
// 「系统与维护 › 插件 › 做新插件用的工具」四个选项（照 dev-tools.json 的默认 / Claude Code / Codex / DeepSeek Harness）挤在一个两选一里，
// 右栏控件那一列只有四百来宽，按钮里的字折成两行，掉到 26 高的框外。字长到一行放不下的选项改成下拉框；按钮里的字一律不折行。
function withKey(s, key, f) {
  for (const pg of s.pages || []) for (const g of pg.groups || []) for (const m of g.items || []) if (m.key === key) f(m);
  return s;
}
// 「高级」和跳转只记在这次打开里：关面板只是把窗口藏起来，页面还是同一个，重开时 Lua 调 window.settings.opened() 清掉。
it('PRO-662 验收退回：关了再开（opened）「高级」又收着；跳转过去后关掉，重开第一下 Esc 就关面板；停在原来那页', () => {
  const P = boot();
  P.load(STATE);
  P.page('外观与位置');
  P.click({ act: 'adv:roam.tune' });
  has(P.main.innerHTML, 'data-key="roam.fast"', '展开了');
  P.settings.opened();
  P.load(STATE);
  eq(P.cur(), '外观与位置', '还是这页');
  ok(!P.main.innerHTML.includes('data-key="roam.fast"'), '重开后「高级」收着');
  has(P.main.innerHTML, 'data-act="adv:roam.tune">展开');
  P.click({ act: 'jump:look.voice' });
  eq(P.cur(), '聊天与问答');
  P.settings.opened();
  P.load(STATE);
  eq(P.cur(), '聊天与问答', '重开停在跳过去的那页');
  ok(!P.main.innerHTML.includes('jumpBack'), '重开后不给「回到」');
  P.posted.length = 0;
  P.key('Escape');
  same(P.posted, [{ type: 'close' }], '第一下 Esc 就关面板');
  eq(P.cur(), '聊天与问答', '没跳回原页');
});

// ---------------------------------------------------------------- PRO-663：每一行写清为什么用不了、存没存上、会不会同步
const copy = (x) => JSON.parse(JSON.stringify(x));
const itemIn = (s, key) => s.pages.flatMap((p) => p.groups).flatMap((g) => g.items).find((m) => m.key === key);
const grpIn = (s, id) => s.pages.flatMap((p) => p.groups).find((g) => g.id === id);
// 右边带这个属性的第一行（照 rowsOf 切的：开头标签上有，或这一行里有）
const rowAt = (P, sel) => P.main.querySelectorAll('*').find((r) => r.matches(sel) || r.querySelector(sel));
const LOC = '<span class="loc">仅本机</span>';

it('总开关关着（PRO-663 方案 2 / 画面要点 1、7）：子项变淡、照样能改，每行写着受哪个开关影响、给「去打开」；鼠标点、↩ 都落到开关那一行，「回到」和 Esc 回原来那一行；打开后提示没了、原值不变', () => {
  const s = copy(STATE);
  itemIn(s, 'roam.enabled').value = false;
  const P = boot();
  P.load(s);
  P.page('外观与位置');
  for (const key of ['roam.wander', 'roam.wanderAfter', 'roam.follow']) {
    const r = rowAt(P, `[data-key="${key}"]`);
    ok(r, key + ' 画出来了');
    has(r.html, '<div class="item off">', key + ' 变淡');
    has(r.html, '「走动」关着，现在不起作用', key + ' 写着受哪个开关影响');
    has(r.html, `data-act="gate:roam.enabled" data-from="key:${key}">去打开</button>`);
  }
  has(rowAt(P, '[data-key="roam.wander"]').html, '<button data-v="on" class="on">', '值留着：照旧是开');
  const gate = rowAt(P, '[data-key="roam.enabled"]').html;
  ok(!gate.includes('class="hint"') && !gate.includes('item off'), '开关自己那一行不提示、不变淡');
  P.posted.length = 0;
  P.click({ v: 'off' }, 'roam.wander');
  same(P.posted.pop(), { type: 'set', key: 'roam.wander', value: false }, '关着也照样能改');
  // 鼠标点「去打开」：开关在同一页，落到它那一行；页顶「回到」写原来那一行的名字
  P.click({ act: 'gate:roam.enabled', from: 'key:roam.wander' });
  eq(P.cur(), '外观与位置', '还在这一页');
  has(P.sel(), 'data-key="roam.enabled"', '落到开关那一行');
  has(P.main.innerHTML, 'data-act="jumpBack">回到「闲着溜达」</button>');
  P.click({ act: 'jumpBack' });
  has(P.sel(), 'data-key="roam.wander"', '回到原来那一行');
  ok(!P.main.innerHTML.includes('data-act="jumpBack"'), '回来后没有「回到」');
  // 键盘：这一行 ↩ 按的是提示里的「去打开」，Esc 回来；␣ 照旧切这一行的开关
  P.key('Enter');
  has(P.sel(), 'data-key="roam.enabled"', '↩ 按提示里的按钮');
  P.posted.length = 0;
  P.key('Escape');
  has(P.sel(), 'data-key="roam.wander"', 'Esc 回到原来那一行');
  ok(!P.posted.some((m) => m.type === 'close'), '这一下 Esc 不关面板');
  P.key(' ');
  eq(P.posted.at(-1).key, 'roam.wander', '␣ 照旧切开关');
  // Lua 把「走动」打开后送回来：提示没了、子项的值没变
  itemIn(s, 'roam.enabled').value = true;
  P.load(s);
  for (const key of ['roam.wander', 'roam.wanderAfter']) {
    const r = rowAt(P, `[data-key="${key}"]`).html;
    ok(!r.includes('class="hint"') && !r.includes('item off'), key + ' 提示没了');
  }
  has(rowAt(P, '[data-key="roam.wander"]').html, '<button data-v="on" class="on">');
  ok(/data-key="roam\.wanderAfter"[^>]*value="2"/.test(P.main.innerHTML), '数字原值还在');
});

it('多层总开关（PRO-663 方案 2）：指向最外面那个关着的开关；开关在收着的「高级」里，点了先展开再落到它；开关不在面板上（插件停了）不算', () => {
  const s = copy(STATE);
  itemIn(s, 'roam.wanderAfter').dim = 'roam.wander';   // 造三层：走动 › 闲着溜达 › 多久没理她算闲着
  itemIn(s, 'roam.wander').value = false;
  const P = boot();
  P.load(s);
  P.page('外观与位置');
  has(rowAt(P, '[data-key="roam.wanderAfter"]').html, '「闲着溜达」关着', '只关了里面那层：指向它');
  itemIn(s, 'roam.enabled').value = false;
  P.load(s);
  const r = rowAt(P, '[data-key="roam.wanderAfter"]').html;
  has(r, '「走动」关着'); ok(!r.includes('「闲着溜达」关着'), '两层都关：指向最外面那个');
  // 再往外一层，开关在收着的「高级」（roam.tune）里
  itemIn(s, 'roam.enabled').dim = 'roam.fast';
  itemIn(s, 'roam.fast').value = false;
  P.load(s);
  ok(!P.main.innerHTML.includes('data-key="roam.fast"'), '「高级」收着');
  has(rowAt(P, '[data-key="roam.wander"]').html, 'data-act="gate:roam.fast" data-from="key:roam.wander"');
  P.click({ act: 'gate:roam.fast', from: 'key:roam.wander' });
  has(P.sel(), 'data-key="roam.fast"', '先展开「高级」再落到那一行');
  // 开关不在面板上（声明撤了）：不指向它
  const s2 = copy(STATE);
  itemIn(s2, 'roam.wanderAfter').dim = 'roam.gone';
  const P2 = boot();
  P2.load(s2);
  P2.page('外观与位置');
  ok(!rowAt(P2, '[data-key="roam.wanderAfter"]').html.includes('class="hint"'), '找不到的开关不提示');
});

it('关「一直在听」（PRO-663 方案 2 / 画面要点 2）：唤醒各项写着受它影响，录声纹照常能点；开着时写现在的状态，缺麦克风权限给「打开系统设置」', () => {
  const s = copy(STATE);
  for (const k of ['listen.wakeIdle', 'listen.wakeSense', 'listen.voiceprint']) itemIn(s, k).dim = 'listen.wake';
  itemIn(s, 'listen.wake').value = false;
  const P = boot();
  P.load(s);
  P.page('语音与麦克风');
  for (const k of ['listen.wakeIdle', 'listen.wakeSense', 'listen.voiceprint']) has(rowAt(P, `[data-key="${k}"]`).html, '「一直在听」关着，现在不起作用', k);
  const vp = rowAt(P, '[data-find="listen.vp"]').html;
  has(vp, 'data-act="vpEnroll">'); ok(!vp.includes('item off') && !vp.includes('class="hint"'), '录声纹不跟着灰');
  ok(!rowAt(P, '[data-key="listen.wake"]').html.includes('现在：'), '关着不写现在的状态');
  itemIn(s, 'listen.wake').value = true;
  s.listen.wakeState = '没有麦克风权限（录到的全是静音）';
  P.load(s);
  const w = rowAt(P, '[data-key="listen.wake"]').html;
  has(w, '<span class="warn">现在：没有麦克风权限（录到的全是静音）</span>');
  has(w, 'data-act="privacyMic">打开系统设置');
  P.posted.length = 0;
  P.click({ act: 'privacyMic' });
  same(P.posted, [{ type: 'openPrivacy', what: 'mic' }]);
  s.listen.wakeState = '在听';
  P.load(s);
  ok(!rowAt(P, '[data-key="listen.wake"]').html.includes('class="hint"'), '在听：不提示');
});

it('插件停了（PRO-663 方案 4 / 画面要点 3）：原来那组留一行占位，写明停了还是没起来、原值还在；按钮去「系统与维护」插件那一行，「回到」、Esc 回占位那一行', () => {
  const s = copy(STATE);
  const roam = grpIn(s, 'roam');
  roam.items = [];
  roam.entries = [{ gone: 'natsume-roam', state: '关了', find: 'gone:roam:natsume-roam', jump: { page: 'system', group: 'plugins.list' } }];
  const asr = grpIn(s, 'listen.asr');
  asr.entries = [{ gone: 'natsume-listen', state: '跳过', reason: '依赖 natsume-ask 关了', find: 'gone:listen.asr:natsume-listen' },
    ...asr.entries.filter((e) => e.key)];
  s.plugins.find((p) => p.name === 'natsume-roam').state = '关了';
  const P = boot();
  P.load(s);
  P.page('外观与位置');
  const g = rowAt(P, '[data-find="gone:roam:natsume-roam"]');
  ok(g, '有占位那一行');
  has(g.html, '<div class="nm">natsume-roam 插件停了<small>这里的设置暂时用不了（原值还在）</small>');
  has(g.html, 'data-act="goto:plugins|plugin:natsume-roam" data-from="find:gone:roam:natsume-roam">去「插件」打开</button>');
  has(P.main.innerHTML, 'data-grp="roam">', '组还在');
  P.click({ act: 'goto:plugins|plugin:natsume-roam', from: 'find:gone:roam:natsume-roam' });
  eq(P.cur(), TITLE.system, '去「系统与维护」');
  has(P.sel(), 'data-find="plugin:natsume-roam"', '落到插件开关那一行');
  has(P.main.innerHTML, `data-act="jumpBack">回到「${TITLE.look}」</button>`);
  P.key('Escape');
  eq(P.cur(), TITLE.look, 'Esc 回原页');
  has(P.sel(), 'data-find="gone:roam:natsume-roam"', '回到占位那一行');
  // 键盘：占位那一行 ↩ 按的就是它的按钮
  P.key('Enter');
  has(P.sel(), 'data-find="plugin:natsume-roam"', '↩ 也去');
  // 没起来：写原因；还声明着的键照常画
  P.page('语音与麦克风');
  const a = rowAt(P, '[data-find="gone:listen.asr:natsume-listen"]').html;
  has(a, 'natsume-listen 插件没起来<small>依赖 natsume-ask 关了。这里的设置暂时用不了（原值还在）</small>');
  ok(rowAt(P, '[data-key="listen.asr"]'), '同一组还声明着的照常画');
});

it('缺密钥、缺依赖（PRO-663 方案 5 / 画面要点 4）：查过钥匙串、确实没存的写明、去配密钥；没查过不提示。微信读不到未读数、回声消除关着或编不出、Whisper 缺环境各写原因', () => {
  const s = copy(STATE);
  s.keys.fish = { ...s.keys.fish, stored: false, known: true };
  const P = boot();
  P.load(s);
  P.page('聊天与问答');
  const v = rowAt(P, '[data-key="voice.engine"]').html;
  has(v, '<span class="warn">没存 Fish Audio 密钥，这一项现在用不了</span>');
  has(v, 'data-act="goto:keys|key:fish" data-from="key:voice.engine">去配密钥</button>');
  P.click({ act: 'goto:keys|key:fish', from: 'key:voice.engine' });
  eq(P.cur(), TITLE.system);
  has(P.sel(), 'data-find="key:fish"', '落到 Fish Audio 那一行');
  s.keys.fish = { ...s.keys.fish, stored: false, known: false };
  P.load(s);
  P.page('聊天与问答');
  ok(!rowAt(P, '[data-key="voice.engine"]').html.includes('class="hint"'), '还没查完钥匙串：不提示');
  // 微信：读不到未读数（夹具里就是读不到）
  P.page('桌面陪伴');
  for (const k of ['wechat.backlog', 'wechat.glance', 'wechat.report', 'wechat.chat']) has(rowAt(P, `[data-key="${k}"]`).html, '这台读不到微信 Dock 图标上的未读数', k);
  ok(!rowAt(P, '[data-key="wechat.quiet"]').html.includes('class="hint"'), '不读未读数的不提示');
  // 回声消除
  s.listen.aecStatus = { recorder: 'ffmpeg', text: '已关闭' };
  s.listen.whisper = { state: 'env_missing', text: '本机语音环境不全' };
  s.listen.env = { items: [{ name: 'Python', ok: false, text: '找不到' }], fixable: true };
  P.load(s);
  P.page('语音与麦克风');
  has(rowAt(P, '[data-find="listen.aecStatus"]').html, 'data-act="gate:listen.aec" data-from="find:listen.aecStatus">去打开');
  P.click({ act: 'gate:listen.aec', from: 'find:listen.aecStatus' });
  has(P.sel(), 'data-key="listen.aec"', '落到「回声消除」');
  s.listen.aecStatus = { recorder: 'ffmpeg', text: '编译失败，使用 ffmpeg' };
  P.load(s);
  has(rowAt(P, '[data-find="listen.aecStatus"]').html, '在命令行里跑 xcode-select --install');
  // Whisper 缺环境：下载按钮灰着，写明要先修环境、去那一行
  const wr = rowAt(P, '[data-find="listen.whisper"]').html;
  has(wr, 'data-act="downloadWhisper" disabled'); has(wr, '要先修好本机语音环境才能下载、识别');
  P.click({ act: 'goto:listen.env|listen.env', from: 'find:listen.whisper' });
  has(P.sel(), 'data-find="listen.env"', '落到本机语音环境那一行');
});

it('没存上、两台改冲突写在那一行（PRO-663 方案 6 / 画面要点 5）：外观开关、聊天朗读、动作预览、语音缓存、档位、按应用表、台词、中文别名；收着的「高级」自己展开；冲突落到行里，别的页的照旧在页顶', () => {
  const s = copy(STATE);
  s.preview = { list: null, why: '还没拿到动作包的段表', speed: 1, loop: false, status: {} };
  s.errors = { 'natsume.hidden': '没存上：甲', 'preview.speed': '没存上：乙', 'natsume.muted': '没存上：丙', 'natsume.chatRead': '没存上：丁',
    'voice.cache': '有 1 个文件删不掉：戊', 'desktop.mode': '没存上：己', 'desktop.appModes': '没存上：庚', 'desktop.lineOverrides': '没存上：辛',
    'launcher.appAlias': '没存上：壬' };
  const P = boot();
  P.load(s);
  P.page('外观与位置');
  has(rowAt(P, '[data-key="natsume.hidden"]').html, '<div class="err">没存上：甲</div>');
  has(rowAt(P, '[data-key="preview:speed"]').html, '<div class="err">没存上：乙</div>');
  P.page('聊天与问答');
  has(rowAt(P, '[data-key="natsume.muted"]').html, '<div class="err">没存上：丙</div>');
  has(rowAt(P, '[data-key="natsume.chatRead"]').html, '<div class="err">没存上：丁</div>');
  has(rowAt(P, '[data-act="clearCache"]').html, '<div class="err">有 1 个文件删不掉：戊</div>', '收着的「高级」自己展开');
  P.page('桌面陪伴');
  has(rowAt(P, '[data-key="tier"]').html, '<div class="err">没存上：己</div>');
  has(rowAt(P, '[data-find="apps.add"]').html, '<div class="err">没存上：庚</div>');
  has(rowAt(P, '[data-act="linesToggle"]').html, '<div class="err">没存上：辛</div>');
  has(P.page('启动器与快捷操作'), '<div class="err">没存上：壬</div><h3 class="sub">启动器搜索用的中文别名');
  // 冲突：这页画了那一行就落在行里（在「高级」里的自己展开），别的页的照旧在页顶
  s.errors = {};
  s.settingConflicts = { 'listen.voiceprintMin': { id: 'c1', mine: 0.3, disk: 0.2 }, 'chat.name': { id: 'c2', mine: '甲' } };
  P.load(s);
  const h = P.page('语音与麦克风');
  const r = rowAt(P, '[data-key="listen.voiceprintMin"]');
  ok(r, '「高级」自己展开了');
  has(r.html, '两台改了这一项 · 本次修改 0.3 · 磁盘上的值 0.2');
  has(r.html, 'data-choice="mine" data-setting="listen.voiceprintMin" data-id="c1">保留本次修改');
  ok(!h.includes('listen.voiceprintMin · 设置冲突'), '不在页顶重复');
  has(h, 'chat.name · 设置冲突', '别的页的照旧在页顶');
});

it('维护操作和按应用表（PRO-663 方案 2、3）：记忆关着时「现在整理」灰着、写明原因、给「去打开」；「按应用换方式」关着时表里各行变淡、照样能改，第一行写明', () => {
  const s = copy(STATE);
  itemIn(s, 'chat.memory').value = false;
  s.chat.memory = false;
  itemIn(s, 'desktop.perApp').value = false;
  const P = boot();
  P.load(s);
  P.page('聊天与问答');
  const t = rowAt(P, '[data-find="chat.remember"]').html;
  has(t, 'data-act="chatRemember" disabled>现在整理');
  has(t, '「记住聊过的事」关着，现在整理不了');
  has(t, 'data-act="gate:chat.memory" data-from="find:chat.remember">去打开');
  P.click({ act: 'gate:chat.memory', from: 'find:chat.remember' });
  has(P.sel(), 'data-key="chat.memory"', '落到「记住聊过的事」');
  P.page('桌面陪伴');
  const first = rowAt(P, '[data-key="app:com.googlecode.iterm2"]').html;
  has(first, '<div class="item off">'); has(first, '「按应用换方式」关着，这张表现在不起作用');
  has(first, 'data-act="gate:desktop.perApp" data-from="key:app:com.googlecode.iterm2">去打开', '从哪来记的是这一个应用那一行，不是「加一行」');
  P.click({ act: 'gate:desktop.perApp', from: 'key:app:com.googlecode.iterm2' });
  has(P.sel(), 'data-key="desktop.perApp"', '落到「按应用换方式」');
  has(P.main.innerHTML, 'data-act="jumpBack">回到「iTerm」</button>', 'MBPM1 黑盒 c3048c90 退回：以前写「从「加一行」跳过来」');
  P.click({ act: 'jumpBack' });
  has(P.sel(), 'data-key="app:com.googlecode.iterm2"', '回到原来那个应用那一行');
  const second = rowAt(P, '[data-key="app:com.colliderli.iina"]').html;
  has(second, '<div class="item off">'); ok(!second.includes('class="hint"'), '只第一行写');
  P.posted.length = 0;
  P.click({ v: 'more' }, 'app:com.googlecode.iterm2');
  ok(P.posted.length > 0, '关着也照样能改');
});

it('仅本机（PRO-663 方案 7 / 画面要点 6）：Lua 标了 localOnly 的行名字后面一个「仅本机」，整组都是的标在小标题上；没标的不画；同步范围照 localNames 列、写明没标的就是同步', () => {
  const P0 = boot();
  P0.load(STATE);
  for (const pg of P0.pages()) ok(!P0.page(pg).includes('class="loc"'), pg + '：Lua 没标就不画');
  const s = copy(STATE);
  const mark = (gid, b) => { grpIn(s, gid).entries.find((e) => e.block === b).localOnly = true; };
  for (const [gid, b] of [['look.basic', 'natsume.hidden'], ['look.basic', 'natsume.scale'], ['roam', 'roam.home'], ['preview.main', 'preview'],
    ['keys.list', 'keys'], ['plugins.list', 'plugins'], ['chat.main', 'chat.memory']]) mark(gid, b);
  itemIn(s, 'roam.wander').localOnly = true;   // 本机的设置键（现在没有，规则一样）
  s.localNames = ['显示', '大小', '家', '动作预览', '插件开关', '密钥'];
  s.preview = { list: null, why: '还没拿到动作包的段表', speed: 1, loop: false, status: {} };
  const P = boot();
  P.load(s);
  let h = P.page('外观与位置');
  has(rowAt(P, '[data-key="natsume.hidden"]').html, '<div class="nm">显示' + LOC);
  has(rowAt(P, '[data-key="natsume.scale"]').html, '<div class="nm">大小' + LOC);
  ok(!rowAt(P, '[data-key="natsume.mode"]').html.includes(LOC), '没标的不画');
  has(rowAt(P, '[data-find="roam.home"]').html, '<div class="nm">家' + LOC);
  has(rowAt(P, '[data-key="roam.wander"]').html, '<div class="nm">闲着溜达' + LOC);
  ok(/data-grp="preview\.main">[^<]*<span class="loc">仅本机<\/span>/.test(h), '整组都是本机的：标在小标题上');
  ok(!rowAt(P, '[data-key="preview:speed"]').html.includes(LOC), '组上标了，行上不重复');
  h = P.page('系统与维护');
  ok(/data-grp="plugins\.list">[^<]*<span class="loc">仅本机<\/span>/.test(h), '插件开关那组标在小标题上');
  has(rowAt(P, '[data-find="key:fish"]').html, '<div class="nm">Fish Audio' + LOC);
  has(h, '没标「仅本机」的设置都随你走、三台同步');
  has(h, '每台各记（各页标了「仅本机」的那些）：显示、大小、家、动作预览、插件开关、密钥。');
  h = P.page('聊天与问答');
  eq((h.match(/class="loc"/g) || []).length, 1, '聊天页只有「她记得的事」');
  has(rowAt(P, '[data-act="memToggle"]').html, LOC + '只存在这台 Mac 上');
});

it('收着的「高级」里没存上（PRO-663 方案 6，MBPM1 黑盒 c3048c90 退回）：自己展开；点「收起」就收起；关了面板再开（Lua 照旧送着这个错误）又自己展开', () => {
  const s = copy(STATE);
  s.errors = { 'listen.wakeFrames': '保存设置失败：Permission denied' };
  const P = boot();
  P.load(s);
  P.page('语音与麦克风');
  has(rowAt(P, '[data-key="listen.wakeFrames"]').html, '<div class="err">保存设置失败：Permission denied</div>', '自己展开、红字在那一行');
  has(rowAt(P, '[data-find="adv:listen.always.adv"]').html, 'data-act="adv:listen.always.adv">收起');
  P.click({ act: 'adv:listen.always.adv' });
  ok(!P.main.innerHTML.includes('data-key="listen.wakeFrames"'), '点「收起」就收起');
  has(rowAt(P, '[data-find="adv:listen.always.adv"]').html, 'data-act="adv:listen.always.adv">展开');
  P.load(s);
  ok(!P.main.innerHTML.includes('data-key="listen.wakeFrames"'), 'Lua 再送一次状态也不自己弹开');
  P.click({ act: 'adv:listen.always.adv' });
  ok(P.main.innerHTML.includes('data-key="listen.wakeFrames"'), '再点「展开」展开');
  P.click({ act: 'adv:listen.always.adv' });
  P.settings.opened();
  P.load(s);
  has(rowAt(P, '[data-key="listen.wakeFrames"]').html, '<div class="err">保存设置失败：Permission denied</div>', '关了面板再开：又自己展开');
});

it('手工收起没出错的「高级」以后，同组再出错照样自己展开（PRO-663 方案 6，第二轮独立审查）：只有出错自己展开的那次点「收起」才记着不再弹开', () => {
  const P = boot();
  P.load(copy(STATE));
  P.page('语音与麦克风');
  ok(!P.main.innerHTML.includes('data-key="listen.wakeFrames"'), '没出错时收着');
  P.click({ act: 'adv:listen.always.adv' });
  ok(P.main.innerHTML.includes('data-key="listen.wakeFrames"'), '手工展开');
  P.click({ act: 'adv:listen.always.adv' });
  ok(!P.main.innerHTML.includes('data-key="listen.wakeFrames"'), '手工收起');
  const s = copy(STATE);
  s.errors = { 'listen.wakeFrames': '保存设置失败：Permission denied' };
  P.load(s);
  has(rowAt(P, '[data-key="listen.wakeFrames"]').html, '<div class="err">保存设置失败：Permission denied</div>', '后来出的错照样自己展开');
  P.click({ act: 'adv:listen.always.adv' });
  P.load(s);
  ok(!P.main.innerHTML.includes('data-key="listen.wakeFrames"'), '出错展开后点了「收起」，Lua 再送状态也不弹开');
});

it('日历、提醒事项没给权限（PRO-663 方案 5，合回 PRO-417）：点「授权并刷新」回来是拒绝或只有写入，那一行给「打开系统设置」；没点过、已给、系统限制的不给', () => {
  const P = boot();
  P.load(STATE);
  ok(!P.page('时间与提醒').includes('data-act="privacy"'), '没点过「授权并刷新」不给（打开页面不查权限，PRO-417）');
  const s = copy(STATE);
  s.permissionMessages = { events: '只有写入权限，读取日程需要完整访问', reminders: '请在系统设置的隐私与安全性中允许访问' };
  s.permissionStatus = { events: 'write', reminders: 'denied' };
  P.load(s);
  const html = P.page('时间与提醒');
  has(html, '<button class="btn" data-act="privacy" data-what="events">打开系统设置</button>');
  has(html, '<button class="btn" data-act="privacy" data-what="reminders">打开系统设置</button>');
  P.click({ act: 'privacy', what: 'reminders' });
  same(P.posted.at(-1), { type: 'openPrivacy', what: 'reminders' });
  s.permissionStatus = { events: 'full', reminders: 'restricted' };
  P.load(s);
  ok(!P.page('时间与提醒').includes('data-act="privacy"'), '已给、系统限制的不给');
});

it('没给权限那一行键盘 ↩ 打开系统设置（PRO-663 方案 5 / 画面要点 7，MBPM1 黑盒 760ff089 G1.5 退回）：「打开系统设置」在行内提示里，↩ 按它、不再按「授权并刷新」', () => {
  const s = copy(STATE);
  s.permissionMessages = { reminders: '请在系统设置的隐私与安全性中允许访问' };
  s.permissionStatus = { reminders: 'denied' };
  const P = boot();
  P.load(s);
  P.page('时间与提醒');
  has(rowAt(P, '[data-find="perm.reminders"]').html, '<div class="hint"><span class="warn">请在系统设置的隐私与安全性中允许访问</span><button class="btn" data-act="privacy" data-what="reminders">打开系统设置</button></div>', '按钮在行内提示里，原因写在它前面');
  P.key('l'); for (let n = 0; n < 40 && !(P.sel() || '').includes('data-find="perm.reminders"'); n++) P.key('j');
  has(P.sel(), 'data-find="perm.reminders"', '键盘选到提醒事项权限那一行');
  const n0 = P.posted.length;
  P.key('Enter');
  same(P.posted.slice(n0), [{ type: 'openPrivacy', what: 'reminders' }], '↩ 打开系统设置，不发 authorizeRefresh');
});

T.done();

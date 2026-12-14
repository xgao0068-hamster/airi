// 启动器 · 网页应用的书签历史搜索（part.js 的 searchWeb，#169 PR-5 提速）：
// 新写法和改之前逐条 match 的写法比，同样的查询给同样的前几条、同样的顺序；主搜索里细比（match）的次数有上限。
// 和 T.load 一样在假 window 里跑 launcher.js、再跑 part.js、把闭包里的函数交出来；
// 中间多一步：把 launcherCore.match 换成会计数的（part.js 一开头就把 match 解构走了，要在它跑之前换），顺手接住 register 拿到主搜索那一段。
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const T = require('../../test/framework.js');
const { it, eq, ok } = T;

const root = path.resolve(__dirname, '../..');
const NOW = Date.UTC(2026, 10, 28, 4, 0, 0);   // 时钟钉住：新旧两边算新旧加分用同一个 now
let clock = NOW;                                 // 页面里 Date.now() 给的；往后拨就是「setWeb 之后过了几天才打字」
let tickMs = 0;                                  // 每调一次 Date.now() 时钟自己走几毫秒（预先算和打字时取的时间差一点）

function stub() {
  const fn = function () { return p; };
  const p = new Proxy(fn, {
    get(t, k) {
      if (k === Symbol.toPrimitive) return () => '';
      if (k === 'value' || k === 'textContent' || k === 'innerHTML') return '';
      if (k === 'length') return 0;
      if (k === 'dataset' || k === 'style') return {};
      if (k === 'then') return undefined;
      return p;
    },
    set() { return true; },
    apply() { return p; },
  });
  return p;
}

function load() {
  clock = NOW; tickMs = 0;
  class FixedDate extends Date { static now() { const c = clock; clock += tickMs; return c; } }
  const sandbox = {
    window: {}, document: stub(), console: { log() {}, warn() {}, error() {} }, URL, Date: FixedDate,
    setInterval() { return 0; }, clearInterval() {}, setTimeout() { return 0; }, clearTimeout() {},
    requestAnimationFrame() {}, Image: function () { return stub(); }, getComputedStyle: () => stub(),
  };
  sandbox.globalThis = sandbox;
  vm.createContext(sandbox);
  vm.runInContext(fs.readFileSync(path.join(root, 'plugins/launcher/launcher.js'), 'utf8'), sandbox, { filename: 'launcher.js' });
  const core = sandbox.window.launcherCore;
  const realMatch = core.match;
  const P = { calls: 0, match: realMatch, host: core.host, core };
  core.match = (name, q) => { P.calls++; return realMatch(name, q); };
  const register = core.register;
  core.register = (p) => { P.part = p; return register(p); };
  const file = 'plugins/launcher-browser/part.js';
  const src = fs.readFileSync(path.join(root, file), 'utf8');
  const end = src.lastIndexOf('})();');
  const names = ['searchWeb'];
  const out = '\n;globalThis.__exports = { ' + names.map((n) => n + ': typeof ' + n + ' === "undefined" ? undefined : ' + n).join(', ') + ' };\n';
  vm.runInContext(src.slice(0, end) + out + src.slice(end), sandbox, { filename: file });
  Object.assign(P, sandbox.__exports);
  P.setWeb = (l) => sandbox.window.launcher.setWeb(l);
  P.setTabs = (l) => sandbox.window.launcher.setTabs(l);
  return P;
}

// 改之前的 searchWeb（751d6599 原样，只把闭包里的 web、tabs、match、host、now 换成参数）
function oldSearchWeb(web, tabs, q, match, host, nowMs) {
  const open = new Set(tabs.map((t) => t.url));
  const now = nowMs / 1000;
  const hits = [];
  for (const x of web) {
    if (open.has(x.url)) continue;
    let m = x.title ? match(x.title, q) : null, score;
    if (m) score = m.tier * 1000 + m.bonus;
    else {
      const um = match(host(x.url), q);
      if (!um || um.tier < 2) continue;
      m = null;
      score = um.tier * 1000 + um.bonus - 500;
    }
    if (x.kind === 'bookmark') score += 150;
    else score += Math.min(x.n || 1, 50) * 2 + Math.max(0, 30 - (now - (x.t || 0)) / 86400 * 2);
    hits.push({ x, m, score });
  }
  hits.sort((a, b) => b.score - a.score);
  return hits;
}

// 造一份历史：带分数一样的（同次数同时间、同标题）、书签、空标题、驼峰、中文、标点、开着的标签页的网址
function rng(seed) { let s = seed >>> 0; return () => { s = (s * 1664525 + 1013904223) >>> 0; return s / 4294967296; }; }
const WORDS = ['GitHub', 'github', 'Pull', 'request', 'Issues', 'Docs', 'API', 'Reference', 'YouTube', 'Gmail', 'Inbox', 'Notion',
  'Linear', 'Figma', 'Hammerspoon', 'WebKit', 'Safari', 'Chrome', '启动器', '夏目', '设置', '文档', '哔哩哔哩', 'Stack', 'Overflow',
  'zhimo-config', 'feat:', 'fix_bug', 'v2.3', '(draft)', '·', 'MDN', 'Array.prototype.map()', 'Rust', 'cargo', 'wiki', 'Wikipedia', 'eBay'];
const HOSTS = ['github.com', 'www.youtube.com', 'mail.google.com', 'notion.so', 'linear.app', 'developer.mozilla.org',
  'stackoverflow.com', 'bilibili.com', 'docs.rs', 'en.wikipedia.org', 'figma.com', 'hammerspoon.org', 'example.com'];
function makeWeb(n, seed) {
  const r = rng(seed);
  const pick = (a) => a[Math.floor(r() * a.length)];
  const nowS = NOW / 1000;
  const out = [];
  for (let k = 0; k < n; k++) {
    const len = 1 + Math.floor(r() * 5);
    const title = r() < 0.05 ? '' : Array.from({ length: len }, () => pick(WORDS)).join(r() < 0.3 ? ' - ' : ' ');
    const url = 'https://' + pick(HOSTS) + '/' + pick(WORDS).replace(/[^\w-]/g, '') + '/' + Math.floor(r() * 50);
    const bm = r() < 0.08;
    const x = { kind: bm ? 'bookmark' : 'history', b: r() < 0.5 ? 'Dia' : 'Chrome', app: 'Dia', url, title };
    if (!bm) {
      x.n = r() < 0.1 ? undefined : Math.floor(r() * 80);
      x.t = r() < 0.2 ? nowS - 86400 * 40 : nowS - Math.floor(r() * 30) * 86400;   // 两成在 15 天以外（新旧加分都是 0，好多同分）
    }
    out.push(x);
  }
  return out;
}
const QUERIES = ['', 'g', 'gi', 'git', 'github', 'gh', 'hub', 'pr', 'pull request', 'issues', 'doc', 'docs', 'api', 'mdn', 'map',
  'youtube', 'yt', 'mail', 'gm', 'notion', 'lin', 'fig', 'hs', 'hammer', 'webkit', 'wk', 'rust', 'cargo', '启动', '夏目', '设置文档',
  'bili', 'zhimo', 'zc', 'feat', 'fix', 'v2', 'draft', 'e', 'a', 'o', 's', 'st', 'so', 'overflow', 'wiki', 'ebay', 'eb', 'x', 'zz',
  'stack overflow', 'array.prototype', 'q', 'mozilla', 'google.com', 'example', '/rust', 'github issues', 'gmail inbox'];
const TABS = [{ b: 'Dia', w: 1, i: 1, title: 'x', url: 'https://github.com/Pull/3' }, { b: 'Dia', w: 1, i: 2, title: 'y', url: 'https://notion.so/Docs/7' }];

const sig = (h) => h.map((y) => y.x.url + '|' + y.x.title + '|' + y.x.kind + '|' + (y.m ? y.m.tier + ':' + y.m.bonus : '-') + '|' + y.score).join('\n');
function firstDiff(a, b) {
  const A = sig(a).split('\n'), B = sig(b).split('\n');
  for (let i = 0; i < Math.max(A.length, B.length); i++) if (A[i] !== B[i]) return '第 ' + (i + 1) + ' 条：新 ' + A[i] + ' ／ 旧 ' + B[i];
  return null;
}

T.section('#169 PR-5 新旧结果一样');

it('t 空格那屏（全比）：3,000 条历史、59 个查询（含空查询），全部结果和顺序都和改之前一样', () => {
  const P = load();
  const web = makeWeb(3000, 7);
  P.setTabs(TABS); P.setWeb(web);
  for (const q of QUERIES) {
    const d = firstDiff(P.searchWeb(q), oldSearchWeb(web, TABS, q, P.match, P.host, NOW));
    ok(!d, '「' + q + '」' + d);
  }
});

it('t 空格那屏只要前 50 条：和改之前的前 50 条一样（分拨提前停也不变）', () => {
  const P = load();
  const web = makeWeb(3000, 11);
  P.setTabs(TABS); P.setWeb(web);
  for (const q of QUERIES) {
    for (const lim of [1, 5, 48, 50]) {
      const d = firstDiff(P.searchWeb(q, lim), oldSearchWeb(web, TABS, q, P.match, P.host, NOW).slice(0, lim));
      ok(!d, '「' + q + '」前 ' + lim + ' 条：' + d);
    }
  }
});

it('主搜索（补到 5 条、细比有上限）：历史不超过上限条数时，任何查询都和改之前一样', () => {
  const P = load();
  const web = makeWeb(1900, 3);
  P.setTabs(TABS); P.setWeb(web);
  for (const q of QUERIES) {
    for (const lim of [5, 3, 1]) {
      const d = firstDiff(P.searchWeb(q, lim, 2000), oldSearchWeb(web, TABS, q, P.match, P.host, NOW).slice(0, lim));
      ok(!d, '「' + q + '」前 ' + lim + ' 条：' + d);
    }
  }
});

it('主搜索、2 万条历史：标题开头就对上的够数（打一两个字最常见）或者筛下来不多（找一页冷门的）时，也和改之前一样', () => {
  const P = load();
  const web = makeWeb(20000, 5);
  // 埋几条冷门的：很旧、只去过一次，排在加分的最后面
  const rare = [
    { kind: 'history', b: 'Dia', app: 'Dia', url: 'https://obscure.example/qq1', title: 'Quokka Quarterly', n: 1, t: 0 },
    { kind: 'history', b: 'Dia', app: 'Dia', url: 'https://obscure.example/qq2', title: 'my quokka notes', n: 1, t: 0 },
    { kind: 'history', b: 'Chrome', app: 'Chrome', url: 'https://quokka.example/', title: '', n: 1, t: 0 },
  ];
  web.splice(17000, 0, ...rare);
  P.setTabs(TABS); P.setWeb(web);
  for (const q of ['quokka', 'quo', 'qq', 'g', 'gi', 'git', 'hammer', 'you', 'wiki', 'obscure', 'zhimo']) {
    const d = firstDiff(P.searchWeb(q, 5, 2000), oldSearchWeb(web, TABS, q, P.match, P.host, NOW).slice(0, 5));
    ok(!d, '「' + q + '」' + d);
  }
  eq(P.searchWeb('quokka', 5, 2000)[0].x.title, 'Quokka Quarterly', '冷门的也找得到');
});

it('setWeb 以后过了几天才打字（新旧加分变小、有的掉到 0）：提前停的判断照样对，前 5 条、前 50 条和改之前一样', () => {
  const P = load();
  const web = makeWeb(3000, 13);
  P.setTabs(TABS); P.setWeb(web);           // 预先排序用的是 NOW 时的加分
  for (const days of [1, 4, 9, 20]) {
    clock = NOW + days * 86400 * 1000;
    for (const q of QUERIES) {
      for (const [lim, cap] of [[5, 2000], [50, undefined]]) {
        const d = firstDiff(P.searchWeb(q, lim, cap), oldSearchWeb(web, TABS, q, P.match, P.host, clock).slice(0, lim));
        ok(!d, days + ' 天后「' + q + '」前 ' + lim + ' 条：' + d);
      }
    }
  }
});

// 6 条标题都是 alpha 的历史：5 条早就过了 15 天（新旧加分 0）、次数 50 → 加分正好 100；
// X 去过 36 次、正好 1 天前（72 + 28 = 100）。预先算时它们同分，打字时时间差一点，X 就比它们高一点或低一点
function nearTies(xFirst) {
  const nowS = NOW / 1000;
  const old = (k) => ({ kind: 'history', b: 'Dia', app: 'Dia', url: 'https://old.example/' + k, title: 'alpha ' + k, n: 50, t: nowS - 86400 * 40 });
  const X = { kind: 'history', b: 'Dia', app: 'Dia', url: 'https://x.example/', title: 'alpha x', n: 36, t: nowS - 86400 };
  const list = [old(1), old(2), old(3), old(4), old(5)];
  if (xFirst) list.unshift(X); else list.push(X);
  return list;
}

it('时钟往回拨 2 秒（预先算的加分比打字时小一点）：差一点点的那条照样排第一，和改之前一样', () => {
  const P = load();
  const web = nearTies(false);
  P.setTabs([]); P.setWeb(web);
  clock = NOW - 2000;
  const old = oldSearchWeb(web, [], 'alpha', P.match, P.host, clock);
  eq(old[0].x.url, 'https://x.example/', '改之前 X 排第一');
  const d = firstDiff(P.searchWeb('alpha', 5, 2000), old.slice(0, 5));
  ok(!d, d);
});

it('open 带来的那份第一次搜索时才预先算（中间时钟走了 1 毫秒）：差一点点的那条不漏，和改之前（按搜索用的那个时间）一样', () => {
  const P = load();
  const nowS = NOW / 1000;
  // X 比「正好 1 天前」晚 0.5 毫秒：NOW 时比那 5 条高一点点，NOW + 1 毫秒时低一点点；
  // Y 新旧加分没掉到 0、排第一，它的分能看出这次搜索用的是哪个时间
  const web = nearTies(true);
  web[0] = Object.assign({}, web[0], { t: nowS - 86400 + 0.0005 });
  web.push({ kind: 'history', b: 'Dia', app: 'Dia', url: 'https://y.example/', title: 'alpha y', n: 50, t: nowS - 43200 });
  P.setTabs([]);
  P.part.open({ web });                 // open 只换 web，第一次搜索时才预先算
  tickMs = 1;
  const got = P.searchWeb('alpha', 5, 2000);
  tickMs = 0;
  const diffs = [NOW, NOW + 1].map((t) => firstDiff(got, oldSearchWeb(web, [], 'alpha', P.match, P.host, t).slice(0, 5)));
  ok(diffs.some((d) => !d), diffs.join(' ； '));
});

it('时间不按整天偏移（+1 毫秒、-2 秒、+3.7 小时、每次取时间都走 1 毫秒），带同分和差一点点的：前 5、前 50 条都和改之前一样', () => {
  const P = load();
  const web = makeWeb(3000, 17).concat(nearTies(true), nearTies(false));
  // 再加一批加分在小数点后很多位才分得开的
  for (let k = 0; k < 7; k++) web.push({ kind: 'history', b: 'Dia', app: 'Dia', url: 'https://f.example/' + k, title: 'alpha f' + k, n: 3, t: NOW / 1000 - 86400 * 2 + k * 1e-7 });
  for (const [shift, tick] of [[1, 0], [-2000, 0], [3.7 * 3600 * 1000, 0], [0, 1]]) {
    P.setTabs(TABS); P.setWeb(web.slice());   // 每轮新数组：在 NOW 预先算
    clock = NOW + shift; tickMs = tick;
    for (const q of QUERIES.concat(['alpha', 'alpha f', 'al'])) {
      for (const [lim, cap] of [[5, 2000], [50, undefined]]) {
        const got = P.searchWeb(q, lim, cap);
        const at = clock;                     // 走着的时钟：旧写法按这次搜索取到的那个时间算（差 1 毫秒内）
        const d = firstDiff(got, oldSearchWeb(web, TABS, q, P.match, P.host, at - tick).slice(0, lim));
        ok(!d, '偏 ' + shift + ' 毫秒、每次走 ' + tick + '「' + q + '」前 ' + lim + ' 条：' + d);
      }
    }
    tickMs = 0;
  }
});

T.section('#169 PR-5 主搜索里细比的次数有上限');

it('主搜索、2 万条历史、只打一个字：match 最多调 2 × 2000 次（改之前每条都调，2 万次以上）', () => {
  const P = load();
  const web = makeWeb(20000, 9);
  P.setTabs(TABS); P.setWeb(web);
  const main = P.part.main.afterApps[1];
  for (const q of ['e', 'a', 'x', 's']) {
    P.calls = 0;
    main(q, q, []);
    ok(P.calls <= 2 * 2000 + 2 * TABS.length, '「' + q + '」调了 ' + P.calls + ' 次');
  }
  P.calls = 0;
  oldSearchWeb(web, TABS, 'e', P.core.match, P.host, NOW);
  ok(P.calls > 20000, '改之前：' + P.calls + ' 次');
});

it('上限的边界：过了筛的超过 2000 条时，加分排在 2000 名以后的散开对上的不比（t 空格那屏照样找得到）', () => {
  const P = load();
  // 2,500 条标题里都散开带着 q、z（都很旧、只去过一次，加分一样、按原顺序排），最后一条加分也一样，但它的 q、z 都在词首、分最高
  const web = [];
  for (let k = 0; k < 2500; k++) web.push({ kind: 'history', b: 'Dia', app: 'Dia', url: 'https://e.example/' + k, title: 'aqbz page ' + k, n: 1, t: 0 });
  web.push({ kind: 'history', b: 'Dia', app: 'Dia', url: 'https://e.example/best', title: 'Quiet Zone', n: 1, t: 0 });
  P.setTabs([]); P.setWeb(web);
  const old = oldSearchWeb(web, [], 'qz', P.match, P.host, NOW);
  eq(old[0].x.title, 'Quiet Zone', '改之前它排第一');
  ok(P.searchWeb('qz', 5, 2000).every((h) => h.x.title !== 'Quiet Zone'), '主搜索里没比到它');
  eq(P.searchWeb('qz', 50)[0].x.title, 'Quiet Zone', 't 空格那屏全比，照样排第一');
  // 标题开头对上的永远先比：同样 2,500 条杂项里，开头就是 q 的那条主搜索也能找到
  web[2500] = { kind: 'history', b: 'Dia', app: 'Dia', url: 'https://e.example/best', title: 'qz tools', n: 1, t: 0 };
  P.setWeb(web.slice());
  eq(P.searchWeb('qz', 5, 2000)[0].x.title, 'qz tools');
});

T.done();

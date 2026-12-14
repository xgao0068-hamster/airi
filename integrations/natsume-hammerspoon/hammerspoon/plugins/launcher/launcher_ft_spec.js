// PRO-430 启动器对齐 5.0：底栏 Esc 提示逐屏一致、「今天」那屏只看不选、收起时长和窗口高度跟设计变量走、命令排位不撞。
// 页面那几条用真的 launcher.js 和插件 part.js、真的按键处理函数，假 DOM 只够读出底栏和列表的 innerHTML；
// 发给 Lua 的消息收在 sent 里，不打开任何应用。静态那几条直接读 launcher.lua、launcher.css、zhimo.css 和各 part.js。
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const T = require('../../test/framework.js');
const { it, eq, ok, has } = T;

const here = __dirname;
const read = (f) => fs.readFileSync(path.join(here, f), 'utf8');

// dur：给页面一个 getComputedStyle，报 .win 的 transition-duration（不给就没有这个函数，和别的 spec 一样）
function boot(dur) {
  const handlers = {};
  const sent = [];
  const noop = () => {};
  function element() {
    const children = new Map();
    let first = null;
    return {
      value: '', innerHTML: '', style: {}, dataset: {}, classList: { add: noop, remove: noop, toggle: noop, contains: () => false },
      focus: noop, select: noop, dispatchEvent: noop, offsetHeight: 0, offsetWidth: 0,
      get firstChild() { return first || (first = element()); },
      addEventListener(name, fn) { this[name] = fn; },
      removeEventListener(name, fn) { if (this[name] === fn) delete this[name]; },
      querySelector(name) {
        if (name === '.pv') return null;   // 剪贴板右栏不画；不能把 'pre' 也置空：这里 getElementById 不带 #，'pre' 就是前缀那个 $pre
        if (!children.has(name)) children.set(name, element());
        return children.get(name);
      },
      querySelectorAll: () => [],
    };
  }
  const doc = element();
  // 真页面用 getElementById('hk')：这里不带 #，和 launcher_select_spec 一样
  const context = vm.createContext({
    performance, Date, Math, JSON, Set, Map, URL, Event: function () {},
    document: {
      readyState: 'loading', documentElement: doc, getElementById: (id) => doc.querySelector(id),
      querySelector: (name) => doc.querySelector(name), addEventListener: (name, fn) => { handlers[name] = fn; },
    },
    window: { webkit: { messageHandlers: { launcher: { postMessage: (msg) => sent.push(msg) } } } },
    setInterval: noop, clearInterval: noop, setTimeout: noop, clearTimeout: noop, requestAnimationFrame: noop,
  });
  if (dur !== undefined) context.getComputedStyle = () => ({ transitionDuration: dur });
  // 和 plugins.json 的登记顺序一样（同分的命令靠登记顺序分先后）
  for (const src of ['launcher.js', '../launcher-procs/part.js', '../launcher-browser/part.js',
    '../launcher-clipboard/part.js', '../launcher-records/part.js']) {
    vm.runInContext(read(src), context, { filename: src });
  }
  handlers.DOMContentLoaded();
  const { launcher, launcherCore } = context.window;
  const input = doc.querySelector('q');
  const type = (q) => { input.value = q; input.input(); };
  const key = (k, o = {}) => handlers.keydown(Object.assign({ key: k, metaKey: false, preventDefault: noop }, o));
  const hk = () => doc.querySelector('hk').innerHTML;
  const body = () => doc.querySelector('body').innerHTML;
  const win = doc.querySelector('win');
  return { launcher, launcherCore, type, key, hk, body, sent, win };
}

const EK_BACK = '<em><b>Esc</b>回到全部</em>';
const endsWithBack = (P, where) => {
  const h = P.hk();
  ok(h.endsWith(EK_BACK), where + '：底栏要以「Esc 回到全部」结尾，实际「' + h + '」');
  eq(h.split('<b>Esc</b>').length - 1, 1, where + '：Esc 只写一次');
};

T.section('「今天」那屏：只看不选（PRO-430 方案 A），底栏写的就是 Esc 真做的');

// 旧代码：5 行统计都能选中（rows() 是 5）、带序号块，底栏写「Esc 收起」，可 Esc 其实是回到全部
it('统计行不能选中、没有序号；底栏是「Esc 回到全部」，没有 ↩', () => {
  const P = boot();
  P.launcher.open({ usage: {} });
  P.type('今天');
  P.key('Enter');
  eq(P.launcherCore.mode(), 'today', '主搜索打「今天」回车进今天那屏');
  P.launcher.setToday({ use: 95, focus: 25, claude: 3, cmds: 0, osu: 2 });
  eq(P.launcherCore.count(), 5, '五行统计都画出来');
  eq(P.launcherCore.rows(), 0, '一行都不能选');
  ok(!/data-i=/.test(P.body()), '没有可点的行（没有 data-i，也就没有序号）');
  ok(!/class="r[^"]*none/.test(P.body()), '统计行不是 none 那种灰字');
  has(P.body(), '1 小时 35 分', '数值照常显示在右边');
  eq(P.hk(), EK_BACK, '底栏只写 Esc 回到全部');
  ok(!P.hk().includes('收起'), '不再写「Esc 收起」');
});

it('回车不对统计行做事；Esc 回到主搜索（和底栏写的一样）', () => {
  const P = boot();
  P.launcher.open({ usage: {} });
  P.type('今天');
  P.key('Enter');
  P.launcher.setToday({ use: 10, focus: 0, claude: 0, cmds: 0, osu: 0 });
  P.sent.length = 0;
  P.key('Enter');
  eq(P.launcherCore.mode(), 'today', '回车不离开这屏');
  ok(!P.sent.some((m) => m.type !== 'log'), '除了日志什么都没发');
  P.key('Escape');
  eq(P.launcherCore.mode(), null, 'Esc 回到全部');
  ok(!P.sent.some((m) => m.type === 'hide'), 'Esc 没有收起面板');
});

// 旧代码写「启动器 → 今天」；PRO-662 重排后这一项在「启动器与快捷操作」页的「启动热键」组
it('关掉了的提示指到设置里真正的那一页「启动器与快捷操作 → 启动热键 → 「今天」那一屏」', () => {
  const P = boot();
  P.launcher.open({ usage: {} });
  P.type('今天');
  P.key('Enter');
  P.launcher.setToday({ off: true });
  has(P.body(), '设置里关掉了（启动器与快捷操作 → 启动热键 → 「今天」那一屏）');
  const page = JSON.parse(fs.readFileSync(path.join(here, '../natsume-settings/settings-manifest.json'), 'utf8'));
  const where = JSON.stringify(page).match(/"launcher\.today":\{"page":"([^"]+)","group":"([^"]+)"/);
  ok(where, '设置清单里找得到 launcher.today 放在哪一页');
  eq(where[1], '启动器与快捷操作', '设置清单里 launcher.today 的页');
  eq(where[2], '启动热键', '设置清单里 launcher.today 的组');
});

T.section('进了哪一屏，底栏都以「Esc 回到全部」结尾');

// 旧代码：剪贴板、结束进程、标签页、osu! 记录这几屏的提示漏了 ek
it('剪贴板（c 空格）', () => {
  const P = boot();
  P.launcher.setClips([{ id: 'a', kind: 'text', text: 'hello', t: Date.now() / 1000 }]);
  P.launcher.open({ usage: {} });
  P.type('c ');
  eq(P.launcherCore.mode(), 'clip');
  endsWithBack(P, '剪贴板');
});

it('结束进程（k 空格）', () => {
  const P = boot();
  P.launcher.open({ usage: {} });
  P.type('k ');
  P.launcher.setProcs([{ pid: 321, name: 'Mail', path: '/Applications/Mail.app', mem: 1e8, cpu: 1 }]);
  eq(P.launcherCore.mode(), 'procs');
  endsWithBack(P, '结束进程');
});

it('标签页（t 空格）', () => {
  const P = boot();
  P.launcher.open({ usage: {} });
  P.type('t ');
  P.launcher.setTabs([{ b: 'Chrome', w: 1, i: 1, title: 'docs', url: 'https://example.com/docs' }]);
  eq(P.launcherCore.mode(), 'tabs');
  endsWithBack(P, '标签页');
});

it('osu! 记录', () => {
  const P = boot();
  P.launcher.open({ usage: {} });
  P.type('osu记录');
  P.key('Enter');
  eq(P.launcherCore.mode(), 'osu', '主搜索打「osu记录」回车进这屏');
  P.launcher.setOsu({ today: { n: 3, pass: 2, secs: 600, top: [] }, week: { n: 9, pass: 7, secs: 3600, top: [] } });
  ok(P.launcherCore.rows() > 0, '有能选的行');
  endsWithBack(P, 'osu! 记录');
});

// 旧代码写「夏目 → 桌面互动 → osu!」；PRO-662 重排后这个开关（osu.launcher）在「桌面陪伴」页的 osu! 组
it('osu! 记录关掉了的提示指到「桌面陪伴 → osu! → 启动器里看记录」', () => {
  const P = boot();
  P.launcher.open({ usage: {} });
  P.type('osu记录');
  P.key('Enter');
  P.launcher.setOsu({ off: true });
  has(P.body(), '设置里关掉了（桌面陪伴 → osu! → 启动器里看记录）');
  const page = JSON.stringify(JSON.parse(fs.readFileSync(path.join(here, '../natsume-settings/settings-manifest.json'), 'utf8')));
  has(page, '"osu.launcher":{"page":"桌面陪伴","group":"osu!"', '设置清单里 osu.launcher 的页和组');
  has(fs.readFileSync(path.join(here, '../natsume-desktop/init.lua'), 'utf8'), 'key = "osu.launcher", label = "启动器里看记录"', '设置里这一项叫「启动器里看记录」');
});

// 旧代码：核心给应用行、文件行写的提示在子屏里也不带 ek（「f 」那屏的文件、文件夹行就是这样）。
// 不起搜文件插件，登记一个假屏，把核心认得的 app / file 行直接放进去
it('核心画的应用行、文件行、最近文件行：进了屏也以「Esc 回到全部」结尾；主搜索的应用行照旧写「只搜一类」', () => {
  const P = boot();
  const now = Date.now() / 1000;
  const rowsOf = {
    app: { kind: 'app', h: P.launcherCore.ROW, key: 'a:x', html: 'Mail', app: { path: '/Applications/Mail.app', name: 'Mail' } },
    dir: { kind: 'file', h: P.launcherCore.ROW, key: 'f:d', html: 'Docs', file: { path: '/Users/x/Docs', dir: true, t: now } },
    file: { kind: 'file', h: P.launcherCore.ROW, key: 'f:f', html: 'a.txt', file: { path: '/Users/x/a.txt', dir: false, t: now } },
    recent: { kind: 'file', h: P.launcherCore.ROW, key: 'f:r', html: 'b.txt', recent: true, file: { path: '/Users/x/b.txt', dir: false, t: now } },
  };
  let pick = 'app';
  P.launcherCore.register({
    name: 'fake',
    prefixes: { z: { mode: 'fake', label: '假屏' } },
    modes: { fake: { build() { P.launcherCore.push(rowsOf[pick]); }, header: () => ['看', '假屏'] } },
  });
  P.launcher.open({ usage: {} });
  for (const k of Object.keys(rowsOf)) {
    pick = k;
    P.type('z ');
    eq(P.launcherCore.mode(), 'fake');
    P.launcherCore.update();
    eq(P.launcherCore.rows(), 1, k + ' 行能选中');
    endsWithBack(P, '子屏里的 ' + k + ' 行');
    P.key('Escape');
    eq(P.launcherCore.mode(), null);
  }
  P.launcher.setApps([{ path: '/Applications/Mail.app', name: 'Mail' }]);
  P.type('mail');
  has(P.hk(), '只搜一类', '主搜索的应用行留着「c t f k m 空格 只搜一类」（用户 10-24 定）');
  ok(!P.hk().includes('<b>Esc</b>'), '主搜索的应用行不加 Esc，免得挤掉「只搜一类」');
});

it('主搜索不变：空框写「Esc 关」，打了字写「Esc 清空」', () => {
  const P = boot();
  P.launcher.open({ usage: {} });
  P.type('');
  has(P.hk(), '<b>Esc</b>关');
  P.type('zzzz');
  has(P.hk(), '<b>Esc</b>清空');
});

T.section('收起：淡出放完才告诉 Lua 藏窗口（PRO-430 黑盒第 6 项）');

const closedMsgs = (P) => P.sent.filter((m) => m.type === 'closed');

// 旧代码：close() 只把 data-state 设成 out，从不发 closed，Lua 按自己的 60ms 藏窗口，比淡出早
it('有动画：close 后先不发；.win 自己的 opacity 过渡放完才发 closed，带这次呼出的代号', () => {
  const P = boot('0.06s, 0.06s');
  P.launcher.open({ gen: 11 });
  P.launcher.close({ keep: true });
  eq(P.win.dataset.state, 'out');
  eq(closedMsgs(P).length, 0, '淡出还没放完');
  ok(typeof P.win.transitionend === 'function', '在等 transitionend');
  P.win.transitionend({ target: P.win, propertyName: 'transform' });
  eq(closedMsgs(P).length, 0, 'transform 先放完不算');
  P.win.transitionend({ target: {}, propertyName: 'opacity' });
  eq(closedMsgs(P).length, 0, '行自己的过渡冒上来的不算');
  P.win.transitionend({ target: P.win, propertyName: 'opacity' });
  eq(closedMsgs(P).length, 1, '淡出放完发一次');
  eq(closedMsgs(P)[0].gen, 11, '带这次呼出的代号');
  ok(P.win.transitionend === undefined, '发完就不再听');
});

it('淡出没放完又呼出：弹出的 opacity 过渡放完不算收起', () => {
  const P = boot('0.06s, 0.06s');
  P.launcher.open({ gen: 1 });
  P.launcher.close({});
  const end = P.win.transitionend;
  P.launcher.open({ gen: 2 });
  P.win.dataset.state = 'in';                // 真页面在下一帧设 in（假的 requestAnimationFrame 不跑）
  end({ target: P.win, propertyName: 'opacity' });
  eq(closedMsgs(P).length, 0, '新的一次开着，不发 closed');
});

it('动画关着（transition-duration 0s，或者没有 getComputedStyle）：马上发 closed', () => {
  const P = boot('0s');
  P.launcher.open({ gen: 3 });
  P.launcher.close({});
  eq(closedMsgs(P).length, 1);
  const Q = boot();
  Q.launcher.open({ gen: 4 });
  Q.launcher.close({});
  eq(closedMsgs(Q).length, 1);
});

T.section('收起时长、窗口高度跟设计变量走（静态）');

const lua = read('launcher.lua');
const cssVar = (src, name) => {
  const m = src.match(new RegExp('--' + name + ':\\s*([0-9.]+)ms'));
  ok(m, '找不到 --' + name);
  return +m[1];
};

// 旧代码：closeDelay = 0.09，--zm-t-out 已经是 60ms，动画放完透明窗口还多挂 30ms
it('closeDelay 等于 zhimo.css 的 --zm-t-out（收起动画用的就是它）', () => {
  const m = lua.match(/closeDelay\s*=\s*([0-9.]+)/);
  ok(m, 'launcher.lua 里找不到 closeDelay');
  const out = cssVar(read('zhimo.css'), 'zm-t-out');
  eq(Math.round(+m[1] * 1000), out, 'closeDelay（毫秒）');
  ok(/\.win\[data-state="out"\][^}]*var\(--t-out\)/.test(read('launcher.css')), '收起过渡用的是 --t-out');
  ok(/--t-out:var\(--zm-t-out\)/.test(read('launcher.css')), '--t-out 取 --zm-t-out');
});

// 旧代码：height = 500，满 9 行要 498，只剩 2 点
it('窗口高度比满 9 行的框至少高 8 点', () => {
  const h = lua.match(/\n\s*height\s*=\s*(\d+)/);
  ok(h, 'launcher.lua 里找不到 height');
  const list = read('launcher.js').match(/LIST = (\d+)/);
  ok(list, 'launcher.js 里找不到 LIST');
  const hdr = 12 + 18;            // .hdr 上留 space-3、13 号小字行高 18
  const full = hdr + 56 + (+list[1]) + 32 + 2 * 2;   // 页头 + 输入行 + 列表区封顶 + 底栏 + 上下 2px 外框
  ok(+h[1] - full >= 8, '窗口高 ' + h[1] + '，满载要 ' + full + '，余量不到 8 点');
});

T.section('字号和网格只取 --zm-*（静态）');

// 旧代码：.ft 12px、.ft .src 11px、.pv .more / .meta 12px 硬编码，比答案卡、聊天卡小一号
it('launcher.css 不写死字号', () => {
  const css = read('launcher.css').replace(/\/\*[\s\S]*?\*\//g, '');
  const bad = css.match(/font-size:\s*[0-9.]+px/g);
  ok(!bad, '还有写死的字号：' + (bad || []).join('、'));
});

it('底栏：按键提示是小字 13（--zm-size-small），输入法名是小标签', () => {
  const css = read('launcher.css');
  ok(/\.ft\{[^}]*font-size:var\(--zm-size-small\)/.test(css), '.ft 用 --zm-size-small');
  ok(/\.ft \.src\{[^}]*font-size:var\(--zm-size-label\)/.test(css), '.ft .src 用 --zm-size-label');
  ok(/\.ft \.src\.zh\{[^}]*font-size:var\(--zm-size-label-zh\)/.test(css), '.ft .src.zh 用 --zm-size-label-zh');
});

// 旧代码：.q 写 28px / 12px / 16px，.hd 写 16px 4px 56px
it('输入行和组名的网格取 --zm-grid-*', () => {
  const css = read('launcher.css');
  ok(/\.q\{[^}]*grid-template-columns:var\(--zm-grid-label\) [^;]*;column-gap:var\(--zm-grid-gap\);[^}]*padding:0 var\(--zm-grid-pad\)/.test(css), '.q 用网格变量');
  ok(/\.hd\{[^}]*padding:0 var\(--zm-grid-pad\) var\(--zm-space-1\) var\(--zm-grid-content-x\)/.test(css), '.hd 用网格变量');
});

T.section('命令排位不撞（静态）');

// 旧代码：播放器和今天都是 20，取色和 osu! 记录都是 21，先后只靠插件登记顺序
it('核心和各插件的命令 order 两两不同', () => {
  const files = ['launcher.js'].concat(fs.readdirSync(path.join(here, '..'))
    .filter((d) => /^launcher-/.test(d) && fs.existsSync(path.join(here, '..', d, 'part.js')))
    .map((d) => '../' + d + '/part.js'));
  const seen = new Map();
  const dup = [];
  for (const f of files) {
    for (const m of read(f).matchAll(/\{\s*order:\s*(-?[0-9.]+)\s*,[^}]*?name:\s*'([^']+)'/g)) {
      if (seen.has(m[1])) dup.push(m[1] + '：' + seen.get(m[1]) + ' / ' + m[2]);
      else seen.set(m[1], m[2]);
    }
  }
  ok(seen.size > 20, '应该读到二十多条命令，只读到 ' + seen.size);
  eq(dup.join('；'), '', '重复的 order');
});

it('改号后先后不变：播放器、今天、取色、osu! 记录', () => {
  const ord = (f, name) => +read(f).match(new RegExp("order:\\s*([0-9.]+),\\s*name:\\s*'" + name))[1];
  const seq = [ord('../launcher-player/part.js', '播放器'), ord('../launcher-records/part.js', '今天'),
    ord('../launcher-color/part.js', '取色'), ord('../launcher-records/part.js', 'osu! 记录')];
  ok(seq.every((v, i) => i === 0 || v > seq[i - 1]), '顺序不对：' + seq.join(' '));
});

T.done();

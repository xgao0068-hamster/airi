// 启动器 · osu! 记录的网页那一块（插件 launcher-records，11-07 晚由 launcher-osu、launcher-today 合并；Lua 那边在 init.lua）。夏目陪玩 osu! 第二批后4：
// 主搜索打「osu」出「osu! 记录」（只打 osu 时 osu! 应用对得更准，这条排在应用后面；打「osu记录」「osujl」「记录」它排第一），回车进这屏：今天、这周两行（首数 · 过了几首 · 多久），下面这周打得最多的三张图。↩ 打开 osu!。
// 数字由 Lua 经桌面互动拿（setOsu），这边只排版；样子照通用的行，不另做外观。
(() => {
  'use strict';
  const L = window.launcherCore;
  const { esc, post, ROW, TWO } = L;

  let osu = null;         // { today: {n, pass, secs, top}, week: {…} } / { off: true } / { none: true }；null 是还没读到

  // 「不到 1 分」「45 分」「1 小时 10 分」
  function dur(sec) {
    const m = Math.floor((sec || 0) / 60);
    if (m < 1) return '不到 1 分';
    if (m < 60) return m + ' 分';
    return Math.floor(m / 60) + ' 小时' + (m % 60 ? ' ' + (m % 60) + ' 分' : '');
  }
  function line(s) {
    if (!s || (!s.n && (s.secs || 0) < 60)) return '还没打';
    return s.n + ' 首 · 过了 ' + s.pass + ' 首 · ' + dur(s.secs);
  }

  function build() {
    if (!osu) { L.push({ kind: 'none', h: ROW, html: '在读…' }); return; }
    if (osu.none) { L.push({ kind: 'none', h: ROW, html: '夏目的桌面互动没起来，读不到记录' }); return; }
    if (osu.off) { L.push({ kind: 'none', h: ROW, html: '设置里关掉了（桌面陪伴 → osu! → 启动器里看记录）' }); return; }
    L.push({ kind: 'osu', h: TWO, key: 'osu:today', html: '今天', sub: line(osu.today), right: '' });
    L.push({ kind: 'osu', h: TWO, key: 'osu:week', html: '这周', sub: line(osu.week), right: '星期一起' });
    const top = (osu.week && Array.isArray(osu.week.top)) ? osu.week.top : [];
    top.forEach((t, i) => L.push({ kind: 'osu', h: ROW, key: 'osu:top' + i, html: esc(t.title), right: '这周打得最多 · ' + t.n + ' 次' }));
  }

  L.register({
    name: 'osu',
    commands: [{ order: 23, name: 'osu! 记录', alias: 'osu jilu 记录 osu记录 osujl osujilu 音游 yinyou 打歌 dage', mode: 'osu', verb: '查看' }],
    modes: {
      osu: { label: 'osu! 记录', build, header: () => ['查看', 'osu! 记录'], enter() { osu = null; post({ type: 'osu' }); } },
    },
    kinds: {
      osu: { html: (it) => ({ sub: esc(it.sub || ''), kind: esc(it.right || '') }),
        hint: (it, k, ek) => k('↩', '打开 osu!') + ek,
        act: () => post({ type: 'osu', what: 'open' }) },
    },
    api: {
      setOsu(v) { osu = v && typeof v === 'object' ? v : { none: true }; if (L.mode() === 'osu') L.update('keep'); },
    },
  });
})();

// 启动器 · 今天的网页那一块（插件 launcher-records，原来的 launcher-today；Lua 那边在 init.lua）。夏目桌面互动第七批 9「晚上算今天的账」：
// 主搜索打「今天」出「今天」，回车进这屏，一行一样：用电脑、专注、Claude 做完、命令跑完、osu!。没有的写「还没有」。只看不选，Esc 回到全部。
// 数字由 Lua 经桌面互动拿（setToday），这边只排版；样子照 launcher-osu 那一屏，不另做外观。
(() => {
  'use strict';
  const L = window.launcherCore;
  const { post, ROW } = L;

  let day = null;         // { use, focus, claude, cmds, osu }（分钟或次数）/ { off } / { none }；null 是还没读到

  function dur(m) {
    m = Math.floor(m || 0);
    if (m < 1) return '不到 1 分';
    if (m < 60) return m + ' 分';
    return Math.floor(m / 60) + ' 小时' + (m % 60 ? ' ' + (m % 60) + ' 分' : '');
  }
  const ROWS = [
    ['use', '用电脑', (v) => dur(v)],
    ['focus', '专注', (v) => dur(v)],
    ['claude', 'Claude 做完', (v) => v + ' 回'],
    ['cmds', '命令跑完', (v) => v + ' 次'],
    ['osu', 'osu!', (v) => v + ' 首'],
  ];

  function build() {
    if (!day) { L.push({ kind: 'none', h: ROW, html: '在算…' }); return; }
    if (day.none) { L.push({ kind: 'none', h: ROW, html: '夏目的桌面互动没起来，读不到记录' }); return; }
    if (day.off) { L.push({ kind: 'none', h: ROW, html: '设置里关掉了（启动器与快捷操作 → 启动热键 → 「今天」那一屏）' }); return; }
    ROWS.forEach(([k, name, fmt]) => {
      const v = +day[k] || 0;
      L.push({ kind: 'today', h: ROW, key: 'today:' + k, html: name, right: v > 0 ? fmt(v) : '还没有' });
    });
  }

  L.register({
    name: 'today',
    commands: [{ order: 21, name: '今天', alias: 'jintian today 今天的账 账 zhang 今日 jinri 统计 tongji', mode: 'today', verb: '查看' }],
    modes: {
      today: { label: '今天', build, header: () => ['查看', '今天'], enter() { day = null; post({ type: 'today' }); } },
    },
    kinds: {
      // 只给人看的统计（PRO-430 定方案 A）：不能选中、没有序号；底栏由核心写「Esc 回到全部」，和这屏 Esc 真的做的一样
      today: { html: (it) => ({ kind: it.right || '' }), readonly: true },
    },
    api: {
      setToday(v) { day = v && typeof v === 'object' ? v : { none: true }; if (L.mode() === 'today') L.update('keep'); },
    },
  });
})();

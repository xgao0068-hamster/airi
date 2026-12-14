// 启动器 · 在这里开命令行的网页那一块（插件 launcher-terminal；Lua 那边在 init.lua）。
// 在 Warp 新开标签，位置是最上层访达窗口的文件夹（Lua 读）。不进命令表，单独排在结果最上面（或应用后面）。
// 插件化重构 R7 从 launcher/launcher.js 原样搬出来。
(() => {
  'use strict';
  const L = window.launcherCore;
  const { esc, match, isCJK, home, post, TWO } = L;

  const TERMINAL = { name: '在这里开命令行', alias: 'terminal 命令行 zhongduan cd mingling shell zaizhelikai' };
  let here = null;        // 「在这里开命令行」会开在哪：{path, why}，why 是 finder 读到了 / none 没有能用的访达窗口 / denied 没允许读访达；null 是这次呼出还没读到
  let hereAsked = false;  // 这次呼出问过 Lua 没有（对上了才问，免得一呼出就弹「想控制访达」）
  let hit = false, top = false;   // 这一次主搜索：对上了没有、排不排最上面

  const pushTerm = () => {
    L.push({ kind: 'term', h: TWO, key: 'term', cmd: TERMINAL, html: esc(TERMINAL.name) });
    if (!hereAsked) { hereAsked = true; post({ type: 'here' }); }
  };

  // 「在这里开命令行」第二行：会开在哪（规范同文件行，路径用等宽）
  function hereText() {
    if (!here) return '在读访达…';
    if (here.why === 'finder') return '<span class="mono">' + esc(home(here.path)) + '</span>';
    if (here.why === 'denied') return '主目录 · <span class="w">还没允许 Hammerspoon 读访达</span>';
    return '主目录 · 没有开着的访达窗口';
  }

  L.register({
    name: 'terminal',
    // 速查（PRO-431）：不进命令表，单独写一条；kind 是填进主搜索后第一行该是哪种
    help: [{ at: 'cmd', order: 89, say: '在这里开命令行', what: 'Warp 开在最上层访达窗口的文件夹', fill: '在这里开命令行', kind: 'term', alias: 'zhongduan Terminal 命令行' }],
    main: {
      // 中文对上就算，字母要两个以上、且对上词首（打 c、t、w 一个字母时不冒出来）。
      // 排最上面：打「命令行」时系统自带的「命令行」应用也对得上，这一条照样在它前面，回车直接就是它（用户 10-30 定）；
      // 别的应用从开头就对上（打 te 找 TextEdit、打 Warp 找到这个应用）时让它排在应用后面。
      first(raw, q, a) {
        const tm = match(TERMINAL.name + ' ' + TERMINAL.alias, q);
        hit = !!(tm && (isCJK(q[0]) ? tm.tier >= 2 : q.length >= 2 && tm.tier >= 3));
        top = hit && !(a.length && a[0].m.tier >= 4 && !/\/Terminal\.app$/.test(a[0].app.path));   // 系统自带的命令行应用按路径识别
        if (top) pushTerm();
      },
      afterApps: [-1, () => { if (hit && !top) pushTerm(); }],   // 应用后面、快捷指令前面
    },
    kinds: {
      term: { html: () => ({ sub: hereText(), kind: '命令 · Warp' }), hint: (it, k, ek) => k('↩', '在 Warp 打开') + k('⌘1–9', '直接打开') + ek,
        act: () => post({ type: 'terminal' }) },
    },
    open() { here = null; hereAsked = false; },
    api: {
      setHere(o) { here = o && o.why ? o : null; if (!L.mode() && L.query().trim()) L.update('keep'); },
    },
  });
})();

// 启动器 · 结束进程的网页那一块（插件 launcher-procs；Lua 那边在 init.lua）。k 空格：列正在跑的应用，↩ 退出、⌥⌘↩ 强制结束。
// 插件化重构 R7 从 launcher/launcher.js 原样搬出来。
(() => {
  'use strict';
  const L = window.launcherCore;
  const { esc, match, marked, post, ROW } = L;

  let procs = null;       // k 空格 正在跑的应用：[{pid, name, path, mem, cpu}]；null 是还没读到

  function fmtMem(b) {
    if (b >= 1024 ** 3) return (b / 1024 ** 3).toFixed(1) + ' GB';
    return Math.max(1, Math.round(b / 1024 ** 2)) + ' MB';
  }

  L.register({
    name: 'procs',
    prefixes: { k: { mode: 'procs', label: '结束进程', help: '列正在跑的应用，↩ 退出' } },
    help: [{ at: 'keys', order: 50, say: '⌥⌘↩', what: '强制结束（k 空格）', alias: 'qiangzhi 杀掉 kill' }],   // 速查（PRO-431）
    modes: {
      procs: {
        build(raw, q) {
          if (!procs) { L.push({ kind: 'none', h: ROW, html: '在读…' }); return; }
          let list = procs.map((p) => ({ p, m: q ? match(p.name, q) : null })).filter((x) => !q || x.m);
          list.sort((a, b) => (q ? b.m.tier - a.m.tier : 0) || b.p.mem - a.p.mem);
          if (list.length) list.forEach((x) => L.push({ kind: 'proc', h: ROW, proc: x.p, key: 'p:' + x.p.pid, html: marked(x.p.name, x.m) }));
          else L.push({ kind: 'none', h: ROW, html: '没有对得上的应用' });
        },
        header: () => ['结束', '正在运行'],
        enter() { procs = null; post({ type: 'procs' }); },
        enterHow: (e) => (e.metaKey && e.altKey ? 'force' : null),
      },
    },
    kinds: {
      proc: { html: (it) => ({ kind: esc(fmtMem(it.proc.mem) + ' · ' + Math.round(it.proc.cpu) + '%') }),
        hint: (it, k, ek) => k('↩', '退出') + k('⌘↩', '在访达中显示') + k('⌥⌘↩', '强制结束') + ek,
        // ⌥⌘↩ 才强制结束；⌘↩、⌘ 点击和别屏一样是在访达中显示
        act(it, how) {
          if (how === 'reveal') post({ type: 'openPath', path: it.proc.path, reveal: true });
          else post({ type: 'quit', pid: it.proc.pid, force: how === 'force' });
        } },
    },
    api: {
      setProcs(list) { procs = Array.isArray(list) ? list : []; if (L.mode() === 'procs') L.update('keep'); },
    },
  });
})();

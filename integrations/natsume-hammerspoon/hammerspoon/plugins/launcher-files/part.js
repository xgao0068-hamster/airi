// 启动器 · 搜文件的网页那一块（插件 launcher-files；Lua 那边在 init.lua）。f 空格：按文件名找主目录里的文件（Spotlight 的 mdfind）。
// 文件那一行（kind: 'file'）的画法、↩ / ⌘↩ / ⌥↩ / ⌘C 在核心里（最新下载那屏也用）。插件化重构 R7 从 launcher/launcher.js 原样搬出来。
(() => {
  'use strict';
  const L = window.launcherCore;
  const { match, marked, post, ROW, TWO, MAX } = L;

  let files = { seq: 0, q: '', list: [] };   // f 空格 最近一次 mdfind 的结果：[{path, dir, t}]
  let fileReq = 0, fileTimer = 0;
  // #235 停手多久才问 Lua：停过一会儿（≥ PAUSE）再打的那个字只等 FIRST；连着打时按自己的打字节奏等
  // （最近几次间隔的 1.5 倍，夹在 MIN 和 CAP 之间），下一个字多半会在这之前来，中间的就合并掉。停手后最多等 CAP（原来固定 120）
  const FIRST = 30, MIN = 60, CAP = 120, PAUSE = 300;
  let lastKey = -1e9, pace = 0;
  let asked = 0, askedQ = '';                 // 问了 Lua 还没回来的那次（序号、查的什么）；0 是没有
  // 启动器收着（核心 close 以后、下次 open 以前）。核心不对外给 shown，看窗口的 data-state：收起时是 'out'，
  // 呼出那一帧是 ''、下一帧 'in'，所以只认 'out'。收着时发的消息 Lua 那边（launcher.lua 的 fromPage）一律丢掉
  const $win = document.getElementById('win');
  const hidden = () => !!$win && $win.dataset.state === 'out';
  const norm = (s) => s.trim().toLowerCase().replace(/\s+/g, ' ');   // 和核心 build() 里的写法一致，回来时好比对
  function ask(q, wait) {
    asked = ++fileReq; askedQ = q;
    post({ type: 'files', q, seq: asked, wait });
  }
  // 不要了：告诉 Lua 掐掉在跑的 mdfind；那次的结果晚到也不收
  function drop() {
    if (!asked) return;
    post({ type: 'files', cancel: true, seq: asked });
    asked = 0; askedQ = '';
  }

  // 文件：按文件名打分，同分时最近改过的在前（一周内的加一点分）
  function searchFiles(q) {
    const now = Date.now() / 1000;
    const hits = [];
    for (const f of files.list) {
      const name = f.path.split('/').pop();
      const m = match(name, q);
      if (!m) continue;
      const age = (now - f.t) / 86400;
      hits.push({ f, name, m, score: m.tier * 1000 + m.bonus + (age < 7 ? 30 - age * 4 : 0) });
    }
    hits.sort((a, b) => b.score - a.score || b.f.t - a.f.t);
    return hits;
  }

  // 放回了文件屏（收起不到 30 秒再呼出，核心的 kept）：这几个字没有结果、也没在问（收起前防抖没到点；
  // 或者先 Esc 退出文件屏掐掉了、再收起），就当场问一次，不然一直「在找…」。有结果（空的也算）、还在问的、
  // 带着字呼出已经在等防抖的，都不动
  function resume() {
    if (L.mode() !== 'files' || hidden() || fileTimer) return;
    const q = norm(L.query());
    if (q.length < 2 || files.q === q || (asked && askedQ === q)) return;
    drop();
    ask(q, 0);
  }

  L.register({
    name: 'files',
    prefixes: { f: { mode: 'files', label: '文件', help: '按文件名找主目录里的文件' } },
    modes: {
      files: {
        build(raw, q) {
          const hits = q.length >= 2 ? searchFiles(q) : [];
          if (hits.length) hits.slice(0, MAX).forEach((h) => L.push({ kind: 'file', h: TWO, file: h.f, key: 'f:' + h.f.path, html: marked(h.name, h.m) }));
          else {
            const msg = q.length < 2 ? '打两个字以上，按文件名找（只找主目录）' : files.q !== q ? '在找…' : '没有找到叫这个名字的文件';
            L.push({ kind: 'none', h: ROW, html: msg });
          }
        },
        header: () => ['打开', '文件'],
      },
    },
    // f 空格：停手一会儿再让 Lua 跑 mdfind（等多久见上面 FIRST / CAP）；结果带着序号回来，只收还在等的那次。
    // 又打了字（查的变了）、删到不够两个字、退出文件屏：在跑的那次当场不要了。上一份结果留着，按新打的字过滤着先显示
    input() {
      const now = performance.now();
      const gap = now - lastKey;
      lastKey = now;
      clearTimeout(fileTimer); fileTimer = 0;
      const q = norm(L.query());
      if (L.mode() !== 'files' || q.length < 2) { drop(); return; }
      if (asked && q === askedQ) return;          // 在找的就是这个（比如只多打了个空格）
      drop();
      if (gap < PAUSE) pace = pace ? (pace + gap) / 2 : gap;
      const wait = gap >= PAUSE ? FIRST : Math.min(CAP, Math.max(MIN, Math.round(pace * 1.5)));
      fileTimer = setTimeout(() => {
        fileTimer = 0;
        if (hidden()) return;     // 还没到点就收起了：发了 Lua 也丢，不发、不记「在问」，再呼出时 resume() 补问
        ask(q, wait);
      }, wait);
    },
    // 收起时不掐：Esc、点别处收起的 30 秒内再呼出会放回这一屏和这几个字（核心的 kept，不走 input），那时要有结果可看
    leave() { clearTimeout(fileTimer); fileTimer = 0; drop(); },
    // 呼出：核心先调这里、后放回上次的屏和字，所以等这次 open 做完（下一拍）再看
    open() { setTimeout(resume, 0); },
    api: {
      setFiles(o) {
        if (!o || !asked || o.seq !== asked) return;
        asked = 0; askedQ = '';
        files = { seq: o.seq, q: o.q, list: Array.isArray(o.list) ? o.list : [] };   // Lua 的空表过桥是 {}
        if (L.mode() === 'files') L.update('keep');
      },
    },
  });
})();

// 读 Dia、Arc、Chrome、Safari 打开着的标签页，打印成 JSON。由 init.lua 用 osascript -l JavaScript 在后台跑。
// 只问正在跑的网页应用（running() 不会把没开的网页应用启动起来）。
// 第一次跑时 macOS 会问「允许 Hammerspoon 控制 Arc / Chrome / Safari 吗」，要用户点允许。
function run() {
  const out = [];
  const browsers = [
    ['Dia', 'Dia', 'title'],
    ['Arc', 'Arc', 'title'],
    ['Google Chrome', 'Chrome', 'title'],
    ['Safari', 'Safari', 'name'],
  ];
  for (const [app, short, titleProp] of browsers) {
    let a;
    try { a = Application(app); if (!a.running()) continue; } catch (e) { continue; }
    try {
      const wins = a.windows();
      for (const w of wins) {
        let wid, titles, urls, ids = [];
        // Dia、Chrome 的标签有稳定的 id：切的时候按 id 找，标签被挪动、前面关了几个也还是原来那一页（#167）。
        // Safari 没有标签 id，Arc 按位置切、切之前核对网址（init.lua）
        // 标题、网址、id 是分几次读的：中间关了、开了、挪了一页，第几个就对不上了（B 的网址配上 C 的 id，回车按 id 切到 C）。
        // 所以前后各读一次 id 把它们夹住，两次一样才算这一窗读齐了；不一样就重读，三次都不齐就不要 id
        // （Chrome 退回按位置切、切前核对网址；Dia 会说列表变了）。启动器停在标签页那屏时每秒读一次，碰上的机会多（#201）
        const byId = short === 'Dia' || short === 'Chrome';
        const readIds = () => { try { return w.tabs.id(); } catch (e) { return null; } };
        let read = false;
        for (let tries = 0; tries < 3 && !read; tries++) {
          const before = byId ? readIds() : null;
          try { const i0 = w.id(), t0 = w.tabs[titleProp](), u0 = w.tabs.url(); wid = i0; titles = t0; urls = u0; } catch (e) { break; }
          if (!byId || !before) { read = true; break; }   // 没有 id 可读（Safari、Arc，或这次读 id 出错）：读一次就够，不带 id
          const after = readIds();
          if (before && after && JSON.stringify(before) === JSON.stringify(after) && after.length === urls.length) { ids = after; read = true; }
        }
        if (!urls) continue;
        if (!read) ids = [];
        for (let i = 0; i < urls.length; i++) {
          if (!urls[i]) continue;
          const t = { b: short, w: wid, i: i + 1, title: titles[i] || '', url: urls[i] };
          if (ids[i]) t.id = ids[i];
          out.push(t);
        }
      }
    } catch (e) { /* 没给权限或网页应用正忙：跳过这一个 */ }
  }
  return JSON.stringify(out);
}

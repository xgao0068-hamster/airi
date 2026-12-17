// 读 Dia、Arc、Chrome、Safari 打开着的标签页，打印成 JSON。由 init.lua 用 osascript -l JavaScript 在后台跑。
// 只问正在跑的网页应用（running() 不会把没开的网页应用启动起来）。
// 第一次跑时 macOS 会问「允许 Hammerspoon 控制 Arc / Chrome / Safari 吗」，要用户点允许。
// NatsumeAIRI 的启动器用 `report [网页应用简名…]` 跑它：只读点名的（没点名就全读），
// 打印 { tabs, read, denied, blocked }，read 是读到了的，denied 是用户没给自动化权限的（-1743），
// blocked 是系统挡住了、没有授权提示可点的（-10004，常见于签名应用的责任归属不对）。不带参数时输出和原来一样。
// 两种原因只看窗口列表和标题、网址这几步的错误码：空列表、别的错误、超时都不算权限问题。可选的标签 id 读不到只是不带 id。
function run(argv) {
  const report = !!argv && argv[0] === 'report';
  const only = report ? argv.slice(1) : [];
  const out = [], read = [], denied = [], blocked = [];
  // -1743：用户拒绝了自动化。-10004：系统不让这个进程发 Apple 事件，也不弹提示
  const kindOf = (e) => (e && e.errorNumber === -1743 ? 'denied' : e && e.errorNumber === -10004 ? 'blocked' : null);
  const browsers = [
    ['Dia', 'Dia', 'title'],
    ['Arc', 'Arc', 'title'],
    ['Google Chrome', 'Chrome', 'title'],
    ['Safari', 'Safari', 'name'],
  ];
  for (const [app, short, titleProp] of browsers) {
    if (only.length && !only.includes(short)) continue;
    let a;
    try { a = Application(app); if (!a.running()) continue; } catch (e) { continue; }
    let problem = null, listed = false;
    try {
      const wins = a.windows();
      listed = true;
      for (const w of wins) {
        let wid, titles, urls, ids = [];
        // Dia、Chrome 的标签有稳定的 id：切的时候按 id 找，标签被挪动、前面关了几个也还是原来那一页（#167）。
        // Safari 没有标签 id，Arc 按位置切、切之前核对网址（init.lua）
        // 标题、网址、id 是分几次读的：中间关了、开了、挪了一页，第几个就对不上了（B 的网址配上 C 的 id，回车按 id 切到 C）。
        // 所以前后各读一次 id 把它们夹住，两次一样才算这一窗读齐了；不一样就重读，三次都不齐就不要 id
        // （Chrome 退回按位置切、切前核对网址；Dia 会说列表变了）。启动器停在标签页那屏时每秒读一次，碰上的机会多（#201）
        const byId = short === 'Dia' || short === 'Chrome';
        const readIds = () => { try { return w.tabs.id(); } catch (e) { return null; } };
        let paired = false;
        for (let tries = 0; tries < 3 && !paired; tries++) {
          const before = byId ? readIds() : null;
          try { const i0 = w.id(), t0 = w.tabs[titleProp](), u0 = w.tabs.url(); wid = i0; titles = t0; urls = u0; } catch (e) { problem = kindOf(e); break; }
          if (!byId || !before) { paired = true; break; }   // 没有 id 可读（Safari、Arc，或这次读 id 出错）：读一次就够，不带 id
          const after = readIds();
          if (before && after && JSON.stringify(before) === JSON.stringify(after) && after.length === urls.length) { ids = after; paired = true; }
        }
        if (problem) break;
        if (!urls) continue;
        if (!paired) ids = [];
        for (let i = 0; i < urls.length; i++) {
          if (!urls[i]) continue;
          const t = { b: short, w: wid, i: i + 1, title: titles[i] || '', url: urls[i] };
          if (ids[i]) t.id = ids[i];
          out.push(t);
        }
      }
    } catch (e) {
      // 列窗口就被挡了；别的错误（网页应用正忙等）：跳过这一个
      problem = kindOf(e);
    }
    if (problem === 'denied') denied.push(short);
    else if (problem === 'blocked') blocked.push(short);
    else if (listed) read.push(short);   // 列窗口没成功（应用刚退出、正忙）：不算读到，也不算权限问题
  }
  return JSON.stringify(report ? { tabs: out, read, denied, blocked } : out);
}

// 启动器 · 网页应用的网页那一块（插件 launcher-browser；Lua 那边在 init.lua）。t 空格：开着的标签页，打了字再搜书签和历史；
// 主搜索里应用后面的「网页」几行：开着的标签页在前，不够 5 条再用书签、历史补上。插件化重构 R8 从 launcher/launcher.js 原样搬出来。
(() => {
  'use strict';
  const L = window.launcherCore;
  const { esc, match, marked, host, fmtDate, post, ROW, TWO, MAX } = L;
  const WEB_IN_MAIN = 5;   // 主搜索里「网页」组最多几条，要看全部就打 t 空格
  // 主搜索里最多拿多少条书签历史去细比（match）：先用子串、按顺序找字这类便宜的检查筛掉对不上的，
  // 过了筛的超过这么多条（只打一两个字时）就不再往下比，t 空格那屏照旧全比（#169 PR-5）
  const MAIN_MATCH = 2000;

  let tabs = [];          // [{b: 网页应用名, w: 窗口 id, i: 第几个标签, title, url}]
  let web = [];           // Dia、Chrome 的书签和历史：[{kind: bookmark|history, b, app, url, title, t, n}]
  // #201 停在标签页那屏时 Lua 隔一会儿重读一次（网页应用里关了、开了标签页跟着变）：进屏说开始，退出说停。
  // 叫「夏目」直接换到命令那屏不经退出（不调 leave）：下一秒（tick）或下一份标签页到了时补一句停。Lua 每次呼出先当成停
  let polling = false;
  function pollTabs(on) {
    if (polling === on) return;
    polling = on;
    post({ type: 'tabsMode', on });
  }

  function tabRow(t, m, two) {
    // 4.0：标签页在哪都是两行（标题、网址），右边写「标签页 · 网页应用」
    return { kind: two ? 'tab' : 'web', h: TWO, tab: t, key: 'w:' + t.b + t.w + ':' + t.url, html: marked(t.title || t.url, m) };
  }

  // 书签和历史的加分：书签 150，历史按次数和新旧（和下面打分用的同一个式子）
  const extra = (x, now) => (x.kind === 'bookmark' ? 150 : Math.min(x.n || 1, 50) * 2 + Math.max(0, 30 - (now - (x.t || 0)) / 86400 * 2));

  // 书签历史换了一份（setWeb、open）时预先算好（#169 PR-5，2 万条时每按一个键逐条算要 90 多毫秒）：
  // 小写的标题和网址（便宜的检查用）、网址那一截（host 每次都要解析网址），按加分从高到低排好（主搜索比到上限就停，先比分高的）。
  // k 是在原来那份里第几条：分数一样时按它排，和改之前（按原顺序稳定排序）一样
  let prepFor = null, prepped = [], prepNow = 0;   // prepNow：预先算加分用的是哪个时间（秒）
  function prep() {
    if (prepFor === web) return prepped;
    const now = prepNow = Date.now() / 1000;
    prepped = web.map((x, k) => {
      const h = host(x.url);
      return { x, k, h, lt: x.title ? x.title.toLowerCase() : '', lh: h.toLowerCase(), pri: extra(x, now) };
    });
    prepped.sort((a, b) => b.pri - a.pri || a.k - b.k);
    prepFor = web;
    return prepped;
  }
  // match(名字, q) 不是 null 的必要条件（不够，所以过了还要 match）：连着出现，或者 q 里的字（空格不算）按顺序都找得到
  function mayMatch(n, q) {
    if (n.includes(q)) return true;
    let from = 0;
    for (const c of q) {
      if (c === ' ') continue;
      const i = n.indexOf(c, from);
      if (i < 0) return false;
      from = i + c.length;
    }
    return true;
  }

  // 标签页：先比标题，比不上再比网址（网址只认连着的，分低一档；散开的网址匹配大多是巧合）
  // 书签和历史（用户 10-25 要的）：标题照常打分，网址只认连着的；书签加分，历史按次数和新旧加一点。
  // 已经开着的标签页不再重复列。
  // limit：只要前几条（主搜索补到 WEB_IN_MAIN 条、t 空格那屏补满 50 行）；cap：最多细比几条（主搜索 MAIN_MATCH，t 空格那屏不给）。
  // 先用便宜的检查分四拨：标题开头就对上的（一定是第 4 档）、网址开头对上的、标题或网址连着对上的、标题只是按顺序找得到字的；
  // 每一拨里按加分从高到低细比。一条最多拿「这一拨能拿的最高分 + 它的加分 + 余量」：已经有 limit 条、第 limit 条比这个还高，
  // 这一拨后面的（加分只会更低）就不用比了；一样高不停（同分要按原顺序排，后面可能有原顺序更靠前的）。结果和改之前一样（同样的前几条、同样的顺序）；
  // 只有过了筛、要细比的超过 cap 条时，后面没比到的不算（边界见 searchweb_spec.js「上限的边界」）
  const byScore = (a, b) => b.score - a.score || a.k - b.k;
  function searchWeb(q, limit, cap) {
    if (limit === 0) return [];
    const open = new Set(tabs.map((t) => t.url));
    const all = prep();                 // 先预先算（open 带来的那份第一次搜索时才算），再取打分用的时间：打分的时间不早于预先算的
    const now = Date.now() / 1000;
    // 余量：时间往后走，新旧那一项只会变小，预先算的加分就是上界；时钟往回拨了，每回拨一天最多多 2 分；再加一点浮点误差
    const slack = Math.max(0, prepNow - now) / 86400 * 2 + 1e-6;
    const head = [], hostHead = [], mid = [], tail = [];
    for (const e of all) {
      if (open.has(e.x.url)) continue;
      if (e.lt && e.lt.startsWith(q)) head.push(e);
      else if (e.lh.startsWith(q)) hostHead.push(e);
      else if (e.lh.includes(q) || (e.lt && e.lt.includes(q))) mid.push(e);
      else if (e.lt && mayMatch(e.lt, q)) tail.push(e);
    }
    // 每一拨不算加分最多几分：标题最多第 3 档（3000，开头对上的在第一拨）；网址开头对上第 4 档减 500（3500），
    // 不在开头最多第 3 档减 500；散开对上（第 1 档）每个字最多加 10
    const scattered = 1000 + 10 * [...q].filter((c) => c !== ' ').length;
    const base = [4000, Math.max(3500, scattered), Math.max(3000, scattered), scattered];
    const hits = [];          // 给了 limit 时只留前 limit 条，按分排好
    let tried = 0;
    [head, hostHead, mid, tail].forEach((group, g) => {
      for (const e of group) {
        if (limit !== undefined && hits.length >= limit) {
          if (hits[limit - 1].score > base[g] + e.pri + slack) break;
        }
        if (cap !== undefined && tried >= cap) break;
        tried++;
        const x = e.x;
        // 网址对上的那两拨里标题可能根本对不上：先便宜地看一眼，免得白调一次 match
        let m = e.lt && (g === 0 || mayMatch(e.lt, q)) ? match(x.title, q) : null, score;
        if (m) score = m.tier * 1000 + m.bonus;
        else {
          if (!e.lh.includes(q)) continue;      // 网址只认连着的（tier ≥ 2 就是连着出现）
          const um = match(e.h, q);
          if (!um || um.tier < 2) continue;
          m = null;
          score = um.tier * 1000 + um.bonus - 500;
        }
        const h = { x, m, score: score + extra(x, now), k: e.k };
        if (limit === undefined) { hits.push(h); continue; }
        let i = hits.length;
        while (i > 0 && byScore(h, hits[i - 1]) < 0) i--;
        if (i < limit) { hits.splice(i, 0, h); if (hits.length > limit) hits.pop(); }
      }
    });
    if (limit === undefined) hits.sort(byScore);
    return hits;
  }
  function webRow(x, m) {
    return { kind: 'hist', h: TWO, web: x, key: 'h:' + x.b + ':' + x.url, html: marked(x.title || host(x.url), m) };
  }

  function searchTabs(q) {
    const hits = [];
    tabs.forEach((t, k) => {
      let m = match(t.title || '', q), score;
      if (m) score = m.tier * 1000 + m.bonus;
      else {
        const um = match(host(t.url), q);
        if (!um || um.tier < 2) return;
        m = null;
        score = um.tier * 1000 + um.bonus - 500;
      }
      hits.push({ t, m, score: score - k * 0.01 });
    });
    hits.sort((a, b) => b.score - a.score);
    return hits;
  }

  // 标签页那几行（主搜索里的 web、t 空格里的 tab 一个样子）
  const tabKind = {
    html: (it) => ({ sub: esc(host(it.tab.url)), kind: '标签页 · ' + esc(it.tab.b) }),
    hint: (it, k, ek) => k('↩', '切过去') + k('⌘C', '复制网址') + k('⌘1–9', '直接打开') + ek,
    name: (it) => it.tab.title + ' ' + it.tab.url,
    act(it, how) {
      if (how === 'copy') post({ type: 'copy', text: it.tab.url });
      // 带上这一行的网址：后台刚换了一份标签页时，Lua 按它核对位置，不拿新列表去对旧的第几个（#201）
      else post({ type: 'tab', b: it.tab.b, w: it.tab.w, i: it.tab.i, id: it.tab.id || null, url: it.tab.url });
    },
    copyable: true,
  };

  L.tabs = () => tabs;   // 播放器认 B 站用

  L.register({
    name: 'browser',
    prefixes: { t: { mode: 'tabs', label: '标签页', help: '开着的标签页，打了字再搜书签和历史' } },
    modes: {
      tabs: {
        build(raw, q) {
          const list = q ? searchTabs(q) : tabs.map((t) => ({ t, m: null }));
          list.slice(0, MAX).forEach((h) => L.push(tabRow(h.t, h.m, true)));
          // 打了字才搜书签和历史，排在开着的标签页后面
          if (q) searchWeb(q, Math.max(0, MAX - L.count())).forEach((h) => L.push(webRow(h.x, h.m)));
          if (!L.count()) L.push({ kind: 'none', h: ROW, html: q ? '标签页、书签、历史里都没有对得上的' : '没有读到打开着的标签页' });
        },
        header: (q) => ['切换', q ? '标签页、书签、历史' : '标签页'],
        enter: () => pollTabs(true),
      },
    },
    main: {
      // 网页：开着的标签页在前，不够 5 条再用书签、历史补上（排在应用和别的插件那几行后面）
      afterApps: [100, (raw, q) => {
        const w = searchTabs(q).slice(0, WEB_IN_MAIN);
        w.forEach((h) => L.push(tabRow(h.t, h.m, false)));
        if (w.length < WEB_IN_MAIN) searchWeb(q, WEB_IN_MAIN - w.length, MAIN_MATCH).forEach((h) => L.push(webRow(h.x, h.m)));
      }],
    },
    kinds: {
      tab: tabKind,
      web: tabKind,
      hist: {
        html: (it) => ({ sub: esc(host(it.web.url)),
          kind: it.web.kind === 'bookmark' ? '书签 · ' + esc(it.web.b) : '历史 · ' + esc(it.web.b) + ' · ' + esc(fmtDate(it.web.t)) }),
        hint: (it, k, ek) => k('↩', '在 ' + esc(it.web.b) + ' 打开') + k('⌘C', '复制网址') + k('⌘1–9', '直接打开') + ek,
        name: (it) => it.web.title + ' ' + it.web.url,
        act: (it, how) => post(how === 'copy' ? { type: 'copy', text: it.web.url } : { type: 'openURL', url: it.web.url, app: it.web.app }),
        copyable: true,
      },
    },
    open(o) {
      polling = false;     // Lua 的 show 已经停了重读；这次呼出放回标签页那屏时 enter 会再说开始
      if (o.tabs) tabs = o.tabs;
      if (o.web) web = o.web;
    },
    leave() { if (L.mode() === 'tabs') pollTabs(false); },
    tick() { if (polling && L.mode() !== 'tabs') pollTabs(false); },
    api: {
      // 标签页是呼出以后才读到的：到了就并进当前结果，选中的那条不动
      setTabs(list) {
        tabs = Array.isArray(list) ? list : [];
        if (polling && L.mode() !== 'tabs') pollTabs(false);
        if (L.mode() === 'tabs' || L.query().trim()) L.update('keep');
      },
      // 书签和历史是呼出以后才读到的（隔两分钟以上才重读）：到了就并进当前结果
      setWeb(list) {
        web = Array.isArray(list) ? list : [];
        prep();            // 收起以后送来的：这时算好，不占打字那一下
        if (L.query().trim() && (L.mode() === 'tabs' || !L.mode())) L.update('keep');
      },
    },
  });
})();

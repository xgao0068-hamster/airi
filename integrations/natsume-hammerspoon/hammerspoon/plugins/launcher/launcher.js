// 纸墨启动器的网页部分：搜索、排序、画列表、键盘、动画。数据由 Lua 那边给（init.lua），
// 用户做了什么再用 postMessage 告诉 Lua。
// 第一轮：打开应用。第二轮：前缀、网页应用标签页、主搜索里的「网页」组、计算器、剪贴板历史。
// 第三轮：结束进程（k 空格）、搜文件（f 空格）、取色（主搜索里的「取色」命令）。
// 2026-10-30：控制本机播放器（m 空格，主搜索里的播放命令）。
// 2026-10-30 反常识第一批：⌘C 只复制不执行、主搜索最后一行永远是「在网页里搜」、网址直接打开、
// Esc 先退一层（前缀 → 主搜索 → 清空 → 收起）、结束进程换成 ⌥⌘↩、刚进前缀按 ⌫ 把「t 」还回去。
// 2026-10-30 日常命令第一批（预览 A）：系统命令（收不回的要按两次 ↩）、保持唤醒、计时器（呼出时排最上面）、
// 运行快捷指令、截屏认字、时区换算、最新下载和最近截图。Lua 那边在 daily.lua。
// 2026-10-30 第二批（预览「启动器第二批」）：打了字时倒数第二行「问 DeepSeek」（⌘↩ 在 Claude 网页版打开）；
// 下一个日程开始前 2 小时到结束一直排在呼出列表最上面，有会议链接 ↩ 直接入会；「日程」列今天和明天。
// 2026-11 插件化重构（R5 起）：各屏一个插件（plugins/launcher-*/part.js），经 window.launcherCore.register 接进来，
// 这里只留核心：应用、命令表、主搜索的排法、画列表、键盘鼠标。register 能给的见文件末尾「给插件用的」那一节。
(() => {
  'use strict';

  // 竖向尺寸，和 launcher.css 里的变量一致
  // 4.0 按场景的版式（规范 P0–P2「快速选择的列表」）：单行 40、两行 56，列表上下各留 8，
  // 一屏最多 9 行（对上 ⌘1–⌘9），列表区封顶 8 + 9 × 40 + 8 = 376。HD 只剩剪贴板右栏「全文」那一行和取色色带用。
  const HD = 32, ROW = 40, TWO = 56, PAD = 8, LIST = 376;
  const MAX = 50;          // 一类最多排 50 条，再多就接着打字缩小范围

  // 前缀：单个字母 + 空格，只认已经做好的那几类（插件经 register({ prefixes }) 加，例如剪贴板的 c、标签页的 t、播放器的 m）
  const PREFIX = {};
  // 不走前缀、从主搜索的「命令」组进去的
  // 插件还能经 register({ modes }) 加：{ label, placeholder, build(raw, q), header(q) → [做什么, 在哪], enter()，
  //   hints(it, k, ek) 整个底栏、canNone(items) 能不能一行都不选、before(n, how) 回车前先看（返回 true 就不往下做）、
  //   key(e, sel) 这一屏自己的键（返回 true 算处理了）、enterHow(e) 回车的另一种做法（结束进程的 ⌥⌘↩ 是 force）、
  //   decorate($q, $sw, $p) 输入行左边的样子、side 右边一栏（剪贴板的全文）：{ minRows 列表区至少几行高, html 那一栏的骨架,
  //   show(pv, it) 选中行变了时填它 } }（前缀的屏 label 写在 prefixes）
  const MODES = {
    events: { label: '日程', placeholder: '打字按标题筛' },
    // 语音命令模式（11-05 设计定稿）：叫一声「夏目」直接进这一屏。只列命令，分夏目 / 系统 / 播放 / 其他四组，
    // 最后一行永远是「在全部里找」，选它回主搜索、带着字。没有前缀标签；Esc 直接收起（不先退回主搜索）
    cmds: { label: null, placeholder: '说命令，或者打字' },
    // 速查（PRO-431，12-06）：主搜索空框打「?」、命令「速查」、⌘/ 进来。列全部能力，回车只带你过去，不直接做事（见「速查」那一节）
    help: { label: '速查', placeholder: '打字筛选', build: (raw, q) => buildHelp(raw, q), header: () => ['速查', '全部'],
      hints: (it, k, ek) => helpHint(it, k, ek) },
  };
  // 命令表。order 是排位：同分时按它排（插件经 register({ commands }) 加进来的也带 order，和搬家前的顺序一样）。
  // 一条命令可以带 row(c, key, armed) 自己画那一行、run(it, how) 回车做什么、hint(it, k, ek) 底栏、kindText 右边的类别、
  // id 行的 key（不给就用 mode / player / sys / name）；
  // confirm 是收不回来的：第一下 ↩ 先变成「再按一次 ↩」，3 秒内再按才 run
  const COMMANDS = [
    { order: 12, name: '日程', alias: 'rc richeng calendar schedule 课表 会议 日历 上课 kebiao huiyi rili', mode: 'events', verb: '列出' },
    // 需求 05 第 22 条：不开命令行也能重载、看报错
    { order: 40, id: 'hsReload', name: '重载 Hammerspoon', alias: 'cz czhs chongzai reload hs 重新加载 重启 chongxinjiazai', verb: '重载',
      run: () => post({ type: 'hs', what: 'reload' }) },
    { order: 41, id: 'hsConsole', name: '打开 Hammerspoon 控制台', alias: 'kzt dkkzt kongzhitai console hs 报错 日志', verb: '打开',
      run: () => post({ type: 'hs', what: 'console' }) },
    // 11-07 晚用户：没地方退出（菜单栏图标早关了）。收不回：按两下 ↩；夏目右键菜单「退出」、口令「退出夏目」都打开这一条
    { order: 42, id: 'hsQuit', name: '退出 Hammerspoon', alias: 'tc tchs tuichu quit exit hs 退出 夏目 关掉夏目 tuichuxiamu', verb: '退出',
      confirm: '确认退出（夏目、启动器、口令一起停）', run: () => post({ type: 'hs', what: 'quit' }) },
    // PRO-431：打「帮助」「快捷键」也能找到速查
    { order: 43, id: 'help', name: '速查', alias: 'sucha 帮助 bangzhu help 能做什么 nengzuoshenme 快捷键 kuaijiejian 语法 yufa 全部能力', mode: 'help', verb: '看' },
  ];

  const $q = document.getElementById('q');
  const $pre = document.getElementById('pre');
  const $body = document.getElementById('body');
  const $win = document.getElementById('win');
  const $ime = document.getElementById('ime');
  const $hk = document.getElementById('hk');
  const $hdr = document.getElementById('hdr');
  const $sw = document.getElementById('sw');
  const $p = document.querySelector('.q .p');

  // 一次呼出只执行一次（#165）：每条消息带上这次呼出的代号 gen（Lua 在 open 里给），Lua 丢掉旧面板迟到的；
  // 发出「做事」的消息（打开、复制、搜……Lua 收到都会收起）以后这次呼出就用掉了（spent），再按回车、点击都不做，
  // 不等 Lua 的 close 回来。插件自己的消息不在这里挡，由 Lua 那边按「已经收起」丢掉
  const SPENDS = new Set(['open', 'openURL', 'openPath', 'copy', 'search', 'ask', 'hs', 'terminalOpen', 'voiceCmd']);
  let gen = null, spent = false;
  let closing = 0;        // 第几次收起：淡出放完时核对还是不是这一次（PRO-430）
  // 结束进程那屏 ↩ 不收起：连按、按住时同一个进程 2 秒内只发一次（不然同一个应用 kill 两回）
  let quitAt = {};
  let posted = 0;         // 发出去几条（act 看这一下回车有没有发出任何消息，见 enter.none）
  let keptPost = false;   // 这一下回车发出的消息里有没有明说「不收起」的（keep: true，播放器那屏），按住回车时才接着做
  const post = (m) => {
    if (gen !== null && m && m.gen === undefined) m = Object.assign({ gen }, m);
    if (m && m.type === 'quit' && m.pid != null) {
      const k = m.pid + (m.force ? ':force' : ''), t = performance.now();
      if (quitAt[k] !== undefined && t - quitAt[k] < 2000) return;
      quitAt[k] = t;
    }
    posted++;
    if (m && SPENDS.has(m.type)) spent = true;
    if (m && m.keep === true) keptPost = true;
    const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.launcher;
    if (h) h.postMessage(m); else console.log('→ Lua', m);
  };

  let apps = [];          // [{path, name, alias, bundleID}]
  let usage = {};         // path → {n: 打开次数, t: 上次打开的时间（秒）}
  let running = [];       // 呼出时正在跑的应用的 path
  let imeLabel = 'ABC';
  let mode = null;        // null 是主搜索；'tabs' 标签页；'clip' 剪贴板；'files' 文件；'procs' 结束进程；'color' 取色；'player' 播放器
  let front = null;       // 呼出前在前台的应用路径（日常命令「退出全部应用，留下前台的」用）
  let armed = null, armTimer = 0;   // 收不回的命令按过一次 ↩：那一行的 key；3 秒没动作退回
  let events = [];        // 今天和明天还没结束的日程（日历，Lua 经夏目读）：[{id, title, cal, start, end, allDay, loc, link, linkKind}]
  const HELP = [];        // 插件登记的速查条目（register({ help })，见「速查」那一节）
  let elsewhere = [];     // 别处的按键（按住右 ⌥ 说话……）：Lua 每次呼出随 open 给，插件开着才有

  // 当前这一屏。items 里组名和行混排；rows 是能选的那些行在 items 里的下标
  let items = [], rows = [], pos = [];
  let sel = 0, top = 0, bodyH = 0, lead = PAD;
  let mouse = null;       // 上一次鼠标位置；鼠标真动了才跟着换选中行
  let enterTimer = 0;
  let openedAt = 0;       // 这次呼出的时间（日志用：从呼出到回车多久）
  let prefixKey = null;   // 这次的前缀是打哪个字母进来的（⌫ 退回时还回去）；从命令进的是 null
  let noPrefix = null;    // ⌫ 退回后的「t 」：输入框还以它开头时不再当前缀
  let kept = null;        // 上次没做成事就收起时留下的 { q, mode, prefixKey, t }：30 秒内再呼出放回去（需求 05 第 13 条）
  const KEEP_MS = 30000;
  let cleared = null;     // Esc 一层层退时清掉的那次 { q, mode, prefixKey }：清空后再 Esc 收起，留的是清掉前的字

  // 这次呼出要不要放回上次的字：不带 query 的普通呼出、插件没指定进哪一屏、收起不到 30 秒
  function keepText(k, o, start, now) {
    return !!(k && !(o && o.query) && !start && now - k.t <= KEEP_MS && (k.q !== '' || k.mode));
  }

  // ---------------------------------------------------------------- 匹配
  // 打分：开头 > 词首 > 连着 > 散开，再按用得多少加权。
  // 加粗（PRO-431，12-06）：命中不在开头才标。词首、连着标出对上的那一段，散开逐字标；开头、完整同名不标（字就在眼睛先看的地方）。
  // pos 是命中在名字里的下标；名字转小写后长度变了（极少数字符）就不给，免得标错字
  const isCJK = (c) => /[㐀-鿿豈-﫿]/.test(c);
  const runOf = (i, n) => Array.from({ length: n }, (_, k) => i + k);
  function wordStarts(s) {
    const out = [0];
    for (let i = 1; i < s.length; i++) {
      const a = s[i - 1], b = s[i];
      if (/[\s\-_.()（）·/:]/.test(a) && !/\s/.test(b)) out.push(i);
      else if (/[a-z]/.test(a) && /[A-Z]/.test(b)) out.push(i);
      else if (isCJK(b) !== isCJK(a) && !/\s/.test(b)) out.push(i);
      else if (/\d/.test(b) && !/\d/.test(a)) out.push(i);
    }
    return out;
  }

  function match(name, q) {
    const n = name.toLowerCase();
    const mapped = n.length === name.length;
    if (n.startsWith(q)) return { tier: 4, bonus: 0 };
    const starts = wordStarts(name);
    const ws = starts.find((i) => n.startsWith(q, i));
    if (ws !== undefined) return mapped ? { tier: 3, bonus: 0, pos: runOf(ws, q.length) } : { tier: 3, bonus: 0 };
    const at = n.indexOf(q);
    if (at >= 0) return mapped ? { tier: 2, bonus: 0, pos: runOf(at, q.length) } : { tier: 2, bonus: 0 };
    // 散开：每个字往后找，词首的那个优先，找不到词首就取最近的
    const isStart = new Set(starts);
    const p = [];
    let from = 0;
    for (const c of q) {
      if (c === ' ') continue;
      let near = -1, best = -1;
      for (let i = from; i < n.length; i++) {
        if (n[i] !== c) continue;
        if (near < 0) near = i;
        if (isStart.has(i)) { best = i; break; }
      }
      const i = best >= 0 ? best : near;
      if (i < 0) return null;
      p.push(i);
      from = i + 1;
    }
    let bonus = 0;
    p.forEach((x, k) => {
      if (isStart.has(x)) bonus += 10;
      if (k > 0) bonus -= Math.min(x - p[k - 1] - 1, 10);
    });
    return mapped ? { tier: 1, bonus, pos: p } : { tier: 1, bonus };
  }

  const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
  // 照 pos 把名字里命中的字包成 <b>（墨绿加粗，launcher.css 的 .nm b）。挨着的字并成一段
  function markAt(name, set) {
    let out = '', open = false;
    for (let i = 0; i < name.length; i++) {
      const hit = set.has(i);
      if (hit && !open) { out += '<b>'; open = true; }
      if (!hit && open) { out += '</b>'; open = false; }
      out += esc(name[i]);
    }
    return out + (open ? '</b>' : '');
  }
  // 只在命中全落在显示的字里时才标：命令屏拿「名字 + 别名」去比、只显示名字，命中在别名里或跨进别名的整行不标。
  // 第 4、5 档（开头、完整同名）不标；别名、拼音对上的没有 pos，也不标
  function marked(name, m) {
    if (!m || m.tier >= 4 || !m.pos || !m.pos.length || m.pos.some((i) => i >= name.length)) return esc(name);
    return markAt(name, new Set(m.pos));
  }

  // ---------------------------------------------------------------- 长名字截头（PRO-431）
  // 名字列放不下、命中又落在右边省略号后面时，开头换成「…」，从命中往前尽量多留字，让命中和它后面几个字露出来。
  // 宽度按真字体量（fitHits 里用 canvas，按粗体量：选中的行主名变粗体、命中本来就是粗体，粗体放得下两种状态都放得下）。
  // 以前按字估（汉字 1、别的 0.55），大写 W 这种宽字母估少了，命中被右边的省略号整段盖住（黑盒 12-06）
  const AFTER = 4;     // 命中后面至少露几个字
  // text 是整行名字，hits 是命中的下标（从小到大），budget 是能放多宽，width(a, b) 是 text.slice(a, b) 有多宽，ell 是「…」有多宽
  // （单位一样就行，渲染时都是 px）。返回从第几个字开始显示（0 是不截）。纯函数，白盒直接测
  function clipFrom(text, hits, budget, width, ell) {
    if (!hits || !hits.length || !(budget > 0)) return 0;
    const first = hits[0];
    const end = Math.min(text.length, hits[hits.length - 1] + 1 + AFTER);
    if (width(0, end) <= budget) return 0;          // 命中本来就看得见
    // 命中这一段（散开的从第一个到最后一个）截了头也放不下：第一个命中本来看得见就不截，看不见就从它开始，右边照旧截断
    if (ell + width(first, end) > budget) return width(0, Math.min(text.length, first + 1 + AFTER)) <= budget ? 0 : first;
    let from = first;
    for (let i = first - 1; i >= 1; i--) {
      if (ell + width(i, end) > budget) break;
      from = i;
    }
    if (/[\udc00-\udfff]/.test(text[from] || '')) from++;   // 别从一对代理字的中间断开（emoji）
    return from;
  }
  // 量字宽的字体：和这一行一样的字号、字体，字重固定 700
  const boldFont = (cs) => '700 ' + cs.fontSize + ' ' + cs.fontFamily;
  let measureCtx = null;
  // 默认的量法：canvas 的 measureText（量的是真字体，含后备的中文字体）。返回 (字符串) => px
  function canvasMeasure(el) {
    if (!measureCtx) measureCtx = document.createElement('canvas').getContext('2d');
    measureCtx.font = boldFont(getComputedStyle(el));
    return (str) => measureCtx.measureText(str).width;
  }
  // 渲染后过一遍：只看名字里只有字和 <b>、并且有命中的行（计算、色块这些自己画的不碰）。先把要量的都量完再改，免得来回排版。
  // measure 可以换（白盒传假的）
  function fitHits(root, measure) {
    const todo = [];
    root.querySelectorAll('.nm').forEach((el) => {
      const kids = Array.from(el.childNodes || []);
      if (!kids.some((c) => c.nodeName === 'B') || kids.some((c) => c.nodeType === 1 && c.nodeName !== 'B')) return;
      const budget = el.clientWidth - 1;
      if (!(budget > 0)) return;
      let text = '';
      const hits = [];
      kids.forEach((c) => {
        const str = c.textContent;
        if (c.nodeName === 'B') for (let i = 0; i < str.length; i++) hits.push(text.length + i);
        text += str;
      });
      let w = (measure || canvasMeasure)(el);
      // 兜底：页面实际排出来（scrollWidth，常规字重）比 canvas 量的粗体还宽，说明 canvas 量少了（网页字体还没载好、后备字体不同），
      // 按实际宽度放大
      const full = w(text);
      if (el.scrollWidth > el.clientWidth && full > 0 && full < el.scrollWidth) { const k = el.scrollWidth / full, raw = w; w = (str) => raw(str) * k; }
      if (w(text) <= budget) return;              // 粗体也整个放得下
      const from = clipFrom(text, hits, budget, (a, b) => w(text.slice(a, b)), w('…'));
      if (from > 0) todo.push({ el, html: '…' + markAt(text.slice(from), new Set(hits.map((i) => i - from).filter((i) => i >= 0))) });
    });
    todo.forEach(({ el, html }) => { el.innerHTML = html; });
  }

  // ---------------------------------------------------------------- 计算器
  // 自己写的小解析器，不用 eval。支持 + - × ÷ * / ^ 括号、小数、千分位逗号、末尾 % 当百分之。
  function calc(src) {
    const s = src.replace(/[,，\s]/g, '').replace(/[×xX]/g, '*').replace(/÷/g, '/').replace(/（/g, '(').replace(/）/g, ')');
    if (!/^[\d.+\-*/^%()]+$/.test(s) || !/\d/.test(s) || !/[+\-*/^%]/.test(s.replace(/^-/, ''))) return null;
    let i = 0;
    const peek = () => s[i];
    function num() {
      const m = /^\d*\.?\d+(?:e[+-]?\d+)?|^\d+\./.exec(s.slice(i));
      if (!m) throw 0;
      i += m[0].length;
      return parseFloat(m[0]);
    }
    function atom() {
      let v;
      if (peek() === '(') { i++; v = expr(); if (peek() !== ')') throw 0; i++; }
      else if (peek() === '-') { i++; return -atom(); }
      else if (peek() === '+') { i++; return atom(); }
      else v = num();
      while (peek() === '%') { i++; v /= 100; }
      return v;
    }
    function pow() { const b = atom(); if (peek() === '^') { i++; return Math.pow(b, pow()); } return b; }
    function term() {
      let v = pow();
      while (peek() === '*' || peek() === '/') { const o = s[i++]; const r = pow(); v = o === '*' ? v * r : v / r; }
      return v;
    }
    function expr() {
      let v = term();
      while (peek() === '+' || peek() === '-') { const o = s[i++]; const r = term(); v = o === '+' ? v + r : v - r; }
      return v;
    }
    try {
      const v = expr();
      if (i !== s.length || !isFinite(v)) return null;
      return +v.toPrecision(12) + '';
    } catch (e) { return null; }
  }

  // ---------------------------------------------------------------- 网址
  // 像网址就第一行「打开 …」，回车用默认网页应用开。认：http(s):// 开头；localhost:端口；四段 IP；
  // 「字.字」最后一段是字母（github.com、docs.example.dev/x、claude.ai:443）。1.5、v2.0、3.14 最后一段是数字，不算。
  function urlOf(raw) {
    const s = raw.trim();
    if (!s || /\s/.test(s)) return null;
    if (/^https?:\/\/[^\s/]+\S*$/i.test(s)) return s;
    if (/^localhost(?::\d{1,5})?(?:[/?#]\S*)?$/i.test(s)) return 'http://' + s;
    if (/^\d{1,3}(?:\.\d{1,3}){3}(?::\d{1,5})?(?:[/?#]\S*)?$/.test(s)) return 'http://' + s;
    if (/^(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}(?::\d{1,5})?(?:[/?#]\S*)?$/i.test(s)) return 'https://' + s;
    return null;
  }

  // 粘贴网址直接打开（11-07 晚用户要：粘进来就用默认网页应用跳过去，不用再按回车）：
  // 只在主搜索、框里原来是空的、粘进来的整段就是网址（urlOf 那几条正则）时；框里已经有字（往搜索词后面粘）、在别的屏里都照旧粘
  function pastedURL(before, text, inMode) {
    if (inMode || (before || '').trim()) return null;
    return urlOf(text || '');
  }

  // ---------------------------------------------------------------- 插件登记的（register）
  // 行的种类 → { html(it) → {name, sub, kind, mono}, render(it, idx) → 整行的 html（不走通用的样子）, head（不可选中的顶行）,
  //   readonly（只给人看的行：照通用的样子画、字不变灰，但不能选中、没有序号，回车不对它做事；「今天」那屏）,
  //   act(it, how), hint(it, k, ek), name(it), copyable, backspace(it), deletable（⌘⌫ 是 act(it, 'delete')） }
  const kinds = {};
  // 主搜索里插件那几行排在哪：top 在计算器前面，afterCalc 在计算器后面、命令和应用前面，afterApps 在应用和「在这里开命令行」后面。
  // 登记时给函数，或 [序号, 函数]（同一处几个插件时按序号排，没给的算 0）
  const mainAt = { first: [], top: [], afterCalc: [], afterApps: [] };   // first 在网址之后、最前面
  const recentTop = [];   // 没打字时排在最上面的（日程之后、最近的应用之前）
  const openHooks = [], tickHooks = [], inputHooks = [], leaveHooks = [];
  const slot = (list, raw, q, apps) => list.forEach((e) => e.f(raw, q, apps));
  // 不可选中、顶在列表最上面的那种行（播放器的「正在放」）：上面照样留 8，可选的行从它下面排
  const isHead = (it) => !!(it && kinds[it.kind] && kinds[it.kind].head);
  // 顶着上边、不可选中的整宽一条（取色的色带）：不留上面的 8
  const isFlush = (it) => !!(it && kinds[it.kind] && kinds[it.kind].flush);
  // 只给人看、不可选中的行（「今天」那屏的统计）：和 none 一样跳过，但照常画成正文色
  const isReadonly = (it) => !!(it && kinds[it.kind] && kinds[it.kind].readonly);
  // 这一屏能不能一行都不选（取色「取之前」：回车就是取色）
  const canNone = () => !!(mode && MODES[mode] && MODES[mode].canNone && MODES[mode].canNone(items));

  // ---------------------------------------------------------------- 搜出这一屏
  const host = (u) => { try { const x = new URL(u); return (x.host.replace(/^www\./, '') + x.pathname).replace(/\/$/, ''); } catch (e) { return u; } };

  function appRow(app, m) { return { kind: 'app', h: ROW, app, key: 'a:' + app.path, html: marked(app.name, m) }; }

  // 拼音（需求 05 第 3 条）：py 是 Lua 给的「全拼 首字母」（哔哩哔哩 "bilibili blbl"）。只和整段输入（去掉空格）比：
  // 全拼或首字母开头对上算 2.5 档（名字开头 4、词首 3 之下，名字中间连着 2 之上），首字母散开对上算 0.5 档（名字散开 1 之下），
  // 英文名应用的排序不被挤乱；只打一个字母不比拼音（c、x 这种多半在找英文名）。不标粗
  function matchPy(py, q) {
    if (!py) return null;
    const s = q.replace(/\s+/g, '');
    if (s.length < 2 || !/^[a-z]+$/.test(s)) return null;
    const [full, ini] = py.split(' ');
    if (full.startsWith(s) || (ini && ini.startsWith(s))) return { tier: 2.5, bonus: 0 };
    if (!ini) return null;
    let i = 0;
    for (const c of s) { i = ini.indexOf(c, i); if (i < 0) return null; i++; }
    return { tier: 0.5, bonus: 0 };
  }

  // 打开次数随时间变淡（需求 05 第 14 条）：n × 0.5^(天数 / 14)，封顶 20。Lua 那边打开时先衰减再加 1（usage.lua）
  const HALF = 14 * 86400;
  function useN(u, now) {
    if (!u) return 0;
    const n = +u.n || 0, age = Math.max(0, (now === undefined ? Date.now() / 1000 : now) - (+u.t || 0));
    return Math.min(n * Math.pow(0.5, age / HALF), 20);
  }

  // 完整同名（#163）：打的就是这个应用的全名，排在所有「开头对上」的前面（5 档），历史再多的更长前缀也挤不掉它。
  // Lua 把显示名、文件名、中文名拼成一个名字（SampleChat 示例信使），names 是拼之前的那几段，每段单独打全了也算
  const norm = (s) => String(s || '').toLowerCase().replace(/\s+/g, ' ').trim();
  function exactName(app, q) {
    if (norm(app.name) === q) return true;
    return Array.isArray(app.names) && app.names.some((n) => norm(n) === q);
  }

  function searchApps(q) {
    const hits = [];
    const now = Date.now() / 1000;
    const val = (m) => (m ? m.tier * 1000 + m.bonus : -Infinity);
    for (const app of apps) {
      let m = exactName(app, q) ? { tier: 5, bonus: 0 } : match(app.name, q);
      // 别名（appAlias、设置面板的英文名）、拼音不显示，所以不标粗；名字对上了也比一比，取高的
      // 设置面板的别名（英文名、近义词）一长串，散开、词中间对上太容易（term 对上 permissions、ps 对上 groups），只认词首对上的
      const a = app.alias ? match(app.alias, q) : null;
      if (a && val(a) > val(m) && !(app.pane && a.tier < 3)) m = { tier: a.tier, bonus: a.bonus };
      const p = matchPy(app.py, q);
      if (p && val(p) > val(m)) m = p;
      if (!m) continue;
      hits.push({ app, m, score: m.tier * 1000 + m.bonus + useN(usage[app.path], now) * 3 });
    }
    // 先比档（完整同名 > 开头 > 词首 > …），同一档里才按散开的加分和打开次数分先后
    hits.sort((a, b) => b.m.tier - a.m.tier || b.score - a.score || a.app.name.length - b.app.name.length || a.app.name.localeCompare(b.app.name));
    return hits;
  }

  const pad2 = (n) => String(n).padStart(2, '0');
  const hm = (t) => { const d = new Date(t * 1000); return pad2(d.getHours()) + ':' + pad2(d.getMinutes()); };
  function dayName(t) {
    const d = new Date(t * 1000), now = new Date();
    const start = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime() / 1000;
    if (t >= start) return '今天';
    if (t >= start - 86400) return '昨天';
    return (d.getMonth() + 1) + '月' + d.getDate() + '日';
  }
  const home = (p) => p.replace(/^\/Users\/[^/]+/, '~');
  function fmtDate(t) {
    const d = new Date(t * 1000), now = new Date();
    if (dayName(t) === '今天') return hm(t);
    if (d.getFullYear() === now.getFullYear()) return (d.getMonth() + 1) + '月' + d.getDate() + '日';
    return d.getFullYear() + '年' + (d.getMonth() + 1) + '月' + d.getDate() + '日';
  }

  function build() {
    const raw = $q.value.trim();
    const q = raw.toLowerCase().replace(/\s+/g, ' ');
    items = [];
    // 4.0 不再插组名：每行右边一列写类别（应用、标签页 · Dia、文件夹…），页头写这一屏在做什么
    const group = () => {};

    if (mode === 'events') {
      const list = events.map((e) => ({ e, m: q ? match(e.title || '', q) : null })).filter((x) => !q || x.m);
      list.forEach((x) => items.push(evRow(x.e, true)));
      if (!items.length) items.push({ kind: 'none', h: ROW, html: events.length ? '没有对得上的日程' : '今天和明天没有日程了' });
      return;
    }

    if (mode === 'cmds') { buildCmds(raw, q); return; }
    if (mode && MODES[mode] && MODES[mode].build) { MODES[mode].build(raw, q); return; }

    if (!q) return recent();

    const url = urlOf(raw);
    if (url) items.push({ kind: 'url', h: ROW, key: 'url', url, html: esc('打开 ' + raw.replace(/^https?:\/\//i, '')) });

    const a = searchApps(q);
    slot(mainAt.first, raw, q, a);   // 插件要排在最前面的（在这里开命令行：要看应用对得上的程度，所以把应用的结果也给它）
    slot(mainAt.top, raw, q);   // 插件的即时结果（计时、保持唤醒、时区……）

    const v = calc(raw);
    if (v !== null) { group('计算'); items.push({ kind: 'calc', h: ROW, key: 'calc', value: v, html: esc(v) }); }

    slot(mainAt.afterCalc, raw, q);   // 插件排在计算器后面的（汇率、音量 40……）

    // 命令：名字或别名的词首对上了（xys、播放）而应用只是散开对上，命令排到应用前面
    const cmds = COMMANDS.map((x) => ({ x, m: match(x.name + ' ' + x.alias, q) })).filter((y) => y.m && y.m.tier >= 2);
    cmds.sort((p, r) => r.m.tier - p.m.tier);
    const cmdFirst = cmds.length && cmds[0].m.tier >= 3 && !(a.length && a[0].m.tier >= 3);
    // 命令行也照「命中不在开头才标」（PRO-431）。插件自己画的行（清空废纸篓这些）显示的就是命令名时照样标；
    // 换了字的（「再按一次 ↩ …」「关掉保持唤醒」）不动
    const pushCmds = () => {
      if (!cmds.length) return;
      group('命令');
      cmds.forEach((y) => { const r = cmdRow(y.x); if (!r.armed && r.html === esc(y.x.name)) r.html = marked(y.x.name, y.m); items.push(r); });
    };
    if (cmdFirst) pushCmds();
    if (a.length) { group('应用'); a.slice(0, MAX).forEach((h) => items.push(appRow(h.app, h.m))); }
    slot(mainAt.afterApps, raw, q, a);   // 插件排在应用后面的（快捷指令、只打城市名的时区……，最后是网页应用的「网页」几行）
    if (!cmdFirst) pushCmds();
    // 主搜索不搜剪贴板（用户 10-25 定：剪贴板内容只在「c 空格」里看，打字时不冒出来）

    const ai = askRow(raw);
    if (ai) items.push(ai);
    // 最后一行永远是「在网页里搜」（以前只在什么都没搜到时才有，有结果时想搜网页没路走）
    items.push({ kind: 'search', h: ROW, key: 'search', html: '在网页里搜「' + esc(raw) + '」' });
  }

  // 日程：「还有 40 分钟」「已开始 12 分钟」，每秒刷新（data-ev）
  function evRel(st, en) {
    const t = Date.now() / 1000;
    if (t < st) {
      const m = Math.ceil((st - t) / 60);
      return '还有 ' + (m < 60 ? m + ' 分钟' : Math.floor(m / 60) + ' 小时' + (m % 60 ? ' ' + (m % 60) + ' 分' : ''));
    }
    if (t < en) return '已开始 ' + Math.floor((t - st) / 60) + ' 分钟';
    return '已结束';
  }
  const evRelHTML = (e) => '<span data-ev="' + e.start + ',' + e.end + '">' + evRel(e.start, e.end) + '</span>';
  const evWhere = (e) => e.linkKind || e.loc || '';
  // 下一个要置顶的：不是全天的、开始前 2 小时到结束之间，取最先开始的（用户 10-30 定：一直待到结束，迟到也一按就进）
  function nextEvent() {
    const t = Date.now() / 1000;
    return events.filter((e) => !e.allDay && e.end > t && e.start - t <= 7200).sort((a, b) => a.start - b.start)[0] || null;
  }
  function evRow(e, inList) {
    const span = e.allDay ? '全天' : hm(e.start) + '–' + hm(e.end);
    const where = evWhere(e);
    let sub, kd;
    if (inList) {
      // 「日程」那屏：第二行写时间和在哪，右边写今天 / 明天（今天还没结束的带上还有多久）
      sub = esc(span) + (where ? ' · ' + esc(where) : '');
      const today = new Date(e.start * 1000).toDateString() === new Date().toDateString() || (e.allDay && e.start <= Date.now() / 1000);
      kd = (today ? '今天' : '明天') + (today && !e.allDay ? ' · ' + evRelHTML(e) : '');
    } else {
      sub = esc(span) + ' · ' + evRelHTML(e) + (where ? ' · ' + esc(where) : '');
      kd = e.link ? '日程 · 入会' : '日程';
    }
    return { kind: 'ev', h: TWO, key: 'ev:' + e.id + ':' + e.start, ev: e, html: esc(e.title || '（没有标题）'), sub, kdHTML: kd };
  }
  // 问 DeepSeek：打了字就有，排在「在网页里搜」上面；只打一两个字母（多半在找应用）、网址时不出
  function askRow(raw) {
    if (/^[a-z0-9]{1,2}$/i.test(raw) || urlOf(raw)) return null;
    return { kind: 'ai', h: TWO, key: 'ai', html: esc('问 DeepSeek'), sub: esc(raw) };
  }

  // ---------------------------------------------------------------- 语音命令模式（11-05）
  // voice：这次是叫「夏目」进来的那一套状态；null 是平时。state：check 在核对 / ack 夏目在应声 / listen 在听 / wait 等你说（倒数）/ idle 停听了
  let voice = null;
  const GROUPS = ['夏目', '系统', '播放', '其他'];
  function cmdGroup(c) {
    if (c.group) return c.group;
    if (c.sys || c.ocr || c.mode === 'dl' || c.mode === 'shots') return '系统';
    if (c.player || c.mode === 'player') return '播放';
    return '其他';
  }
  // 收不回的（带 confirm 的、重载）和结束进程：声音只能选中，执行要手按（设计第 5 条）
  function voiceSafe(it) {
    if (!it) return false;
    if (mode === 'procs' || it.kind === 'proc') return false;
    if (it.kind === 'cmd' && (it.cmd.confirm || it.cmd.id === 'hsReload')) return false;
    return true;
  }
  // 语音确认（11-07，夏目把拿不准的命令填进来等回车）：结束进程这一类说完整的「确定结束」也能做；带两次确认的、重载照旧只能手按
  function voiceSure(it) {
    if (!it) return false;
    if (it.kind === 'cmd') return false;
    return mode === 'procs' || it.kind === 'proc';
  }
  function buildCmds(raw, q) {
    const vc = (voice && voice.cmds) || [];
    const dup = new Set(vc.map((c) => c.id));
    const list = [];
    vc.forEach((c, i) => list.push({ c, g: c.group || '夏目', order: i, v: true }));
    COMMANDS.forEach((c) => { if (!(c.group === '夏目' && dup.has(c.natsume))) list.push({ c, g: cmdGroup(c), order: 100 + c.order, v: false }); });
    const hits = [];
    for (const x of list) {
      const m = q ? match(x.c.name + ' ' + (x.c.alias || ''), q) : null;
      if (q && !m) continue;
      hits.push(Object.assign({ m, score: m ? m.tier * 1000 + m.bonus : 0 }, x));
    }
    for (const g of GROUPS) {
      const inG = hits.filter((h) => h.g === g).sort((a, b) => b.score - a.score || a.order - b.order);
      if (!inG.length) continue;
      items.push({ kind: 'gh', h: HD, html: esc(g) });
      inG.forEach((h) => items.push(h.v
        ? { kind: 'vcmd', h: ROW, key: 'v:' + h.c.id, vc: h.c, html: marked(h.c.name, h.m) }
        : Object.assign(cmdRow(h.c), { html: marked(h.c.name, h.m), kdText: g === '夏目' ? '夏目' : null })));
    }
    items.push({ kind: 'all', h: ROW, key: 'all', html: raw ? '在全部里找「' + esc(raw) + '」' : '在全部里找' });
  }

  // 命令那一行。插件的命令可以自己画（c.row，日常命令的保持唤醒、清空废纸篓、退出全部应用）；
  // 收不回的按过一次 ↩ 后换成「再按一次 ↩ …」（预览 A）
  function cmdRow(c) {
    const key = 'cmd:' + (c.mode || c.id || c.player || c.sys || c.name);
    if (c.row) return c.row(c, key, armed === key);
    if (armed === key) return { kind: 'cmd', h: TWO, key, cmd: c, html: esc('再按一次 ↩ ' + c.name), sub: '', armed: true };
    return { kind: 'cmd', h: ROW, key, cmd: c, html: esc(c.name), sub: '' };
  }

  // ---------------------------------------------------------------- 速查（PRO-431，12-06）
  // 五组，都从登记的东西生成，不另写一份清单（插件关了它那几行自然没有）：
  //   只搜一类：前缀（PREFIX；登记前缀时可以多带一句 help 说明）
  //   直接打：核心的几条 + 插件 register({ help }) 里 at: 'type' 的
  //   按键：核心的几条 + 插件 help 里 at: 'keys' 的（只属于某一屏的键由那个插件写）
  //   别处：Lua 每次呼出随 open 给的 elsewhere（按住右 ⌥ 说话……，那个插件开着才有）
  //   命令：命令表 COMMANDS 全部 + 插件 help 里 at: 'cmd' 的（不进命令表的，如在这里开命令行）
  // 一条：{ at, say 写法, what 说明, fill 回车填进主搜索的字（不给就只是说明）, kind 填进去后第一行该是哪种（白盒核对示例没过时）,
  //   alias 筛选时多认的字, order 组里的先后 }
  // 回车只带你过去：前缀进那一屏；有 fill 的回主搜索把字填好，看清结果再按一次。收不回的命令在这里按回车也不会执行
  const HELP_GROUPS = [['pre', '只搜一类'], ['type', '直接打'], ['keys', '按键'], ['else', '别处'], ['cmd', '命令']];
  const PREFIX_ORDER = 'ctfkm';   // 和主搜索底栏「c t f k m 空格」一个顺序
  const CORE_HELP = [
    { at: 'type', order: 0, say: '2*(3+4)', what: '计算，↩ 复制结果', fill: '2*(3+4)', kind: 'calc', alias: 'jisuan 计算器 算式' },
    { at: 'type', order: 50, say: 'github.com', what: '网址直接打开', fill: 'github.com', kind: 'url', alias: 'wangzhi 网址 链接' },
    { at: 'type', order: 90, say: '随便一句话', what: '问 DeepSeek，或在网页里搜', alias: 'ai 搜索 sousuo' },
    { at: 'keys', order: 0, say: '⌘1–9', what: '对第几行直接回车' },
    { at: 'keys', order: 10, say: '⌘↩', what: '在访达中显示 · 在日历中打开 · 在 Claude 打开' },
    { at: 'keys', order: 20, say: '⌥↩', what: '在 Warp 打开文件夹' },
    { at: 'keys', order: 30, say: '⌘C', what: '复制路径、网址、结果、会议链接', alias: 'fuzhi 复制' },
    { at: 'keys', order: 80, say: '⌫', what: '空框时退回全部', alias: 'shanchu 退格' },
    { at: 'keys', order: 90, say: 'Esc', what: '先退一层' },
    { at: 'keys', order: 95, say: '⌘/', what: '打开、关掉速查' },
    { at: 'cmd', order: 90, say: '蓝牙、显示器…', what: '系统设置直达，打设置页的名字', fill: '蓝牙', alias: 'xitongshezhi 系统设置 偏好' },
  ];
  function helpList() {
    const by = { pre: [], type: [], keys: [], else: [], cmd: [] };
    const rank = (c) => (PREFIX_ORDER.indexOf(c) + 1) || 99;
    Object.keys(PREFIX).sort((a, b) => rank(a) - rank(b) || a.localeCompare(b)).forEach((c) => {
      const p = PREFIX[c];
      by.pre.push({ at: 'pre', say: c + ' 空格', what: p.help || p.label || '', prefix: c, alias: p.label || '' });
    });
    CORE_HELP.concat(HELP).forEach((h) => { if (h && by[h.at] && h.at !== 'pre' && h.at !== 'else' && h.say) by[h.at].push(h); });
    elsewhere.forEach((h) => { if (h && h.say) by.else.push({ at: 'else', say: String(h.say), what: String(h.what || '') }); });
    COMMANDS.forEach((c) => {
      if (c.mode !== 'help') by.cmd.push({ at: 'cmd', order: c.order, say: c.name, what: cmdGroup(c), fill: c.name, alias: c.alias || '', kd: true });
    });
    ['type', 'keys', 'cmd'].forEach((g) => by[g].sort((a, b) => (a.order || 0) - (b.order || 0)));
    return by;
  }
  function buildHelp(raw, q) {
    const by = helpList();
    for (const [g, title] of HELP_GROUPS) {
      const list = by[g].filter((h) => !q || match(h.say + ' ' + h.what + ' ' + (h.alias || ''), q));
      if (!list.length) continue;
      items.push({ kind: 'gh', h: HD, html: esc(title) });
      list.forEach((h) => items.push({ kind: 'help', h: ROW, key: 'help:' + g + ':' + h.say, help: h, mono: g === 'pre' || g === 'type', wide: !!h.kd,
        html: marked(h.say, q ? match(h.say, q) : null), whatHTML: marked(h.what, q ? match(h.what, q) : null) }));
    }
    if (!items.length) items.push({ kind: 'none', h: ROW, html: '没有对得上的' });
  }
  function helpHint(it, k, ek) {
    if (!it || it.kind !== 'help') return ek;
    if (it.help.prefix) return k('↩', '进去') + ek;
    if (it.help.fill) return k('↩', '试一下') + ek;
    return '<em>只是说明</em>' + ek;
  }
  // 回车：返回 actWhy（日志里记停在哪一步）
  function helpGo(h) {
    if (h.prefix && PREFIX[h.prefix]) { enterPrefix(h.prefix); return 'help-prefix'; }
    if (h.fill) { fillMain(h.fill); return 'help-fill'; }
    return 'help-info';
  }
  // ⌘/：进速查；已经在速查里就回到全部
  function toggleHelp() {
    const was = mode === 'help';
    liveOff();
    leaveMode();
    if (!was) { setMode('help'); prefixKey = null; }
    $q.value = '';
    update();
  }

  // 还没输入：按最近打开排；装好头几天没有记录时，先列正在跑的。有日程、有计时在走时，排在最上面
  function recent() {
    const nx = nextEvent();
    if (nx) items.push(evRow(nx, false));
    recentTop.forEach((f) => f());   // 插件的（正在走的计时……）
    const byPath = new Map(apps.map((a) => [a.path, a]));
    const used = apps.filter((a) => usage[a.path]).sort((a, b) => usage[b.path].t - usage[a.path].t);
    const list = used.slice(0, 7);
    for (const p of running) {
      if (list.length >= 7) break;
      const a = byPath.get(p);
      if (a && !list.includes(a)) list.push(a);
    }
    if (!list.length) return;
    // 4.0 不插组名（页头已经写「打开 · 最近」）；以前这里的组名行画出来是一行「undefined」
    list.forEach((a) => items.push(appRow(a, null)));
  }

  // ---------------------------------------------------------------- 画
  // 结构：.vp 视口 > .list（所有组名和行）；.sticky 是吸在顶上的组名；.sb 滚动条。
  // 换结果时重建 .list；上下选、滚动只改 transform，好让它们滑过去。
  // 只放整行：框高在一批结果第一次排出来时算好，之后滚动不变；露不全的行藏起来。
  // 一行：标签列（编号，当前项变墨绿方块）| 正文列（主名 16 号，两行的再加一行 12 号小字）| 右边类别。
  // 规范 P3：列表里不放应用图标和网站方块，编号代替。编号在 place() 里按这一屏从上往下填 1–9。

  function itemHTML(it, idx) {
    if (kinds[it.kind] && kinds[it.kind].render) return kinds[it.kind].render(it, idx);
    if (it.kind === 'gh') return '<div class="hd" data-k="' + idx + '">' + it.html + '</div>';   // 命令那屏的组名
    const n = rows.indexOf(idx);
    const k = Math.min(n < 0 ? 0 : n, 7);
    let name = it.html, sub = '', kind = '', mono = false;
    const kh = kinds[it.kind];
    if (kh && kh.html) ({ name = name, sub = '', kind = '', mono = false } = kh.html(it));
    else if (it.kind === 'app') kind = it.app.pane ? '系统设置' : '应用';
    else if (it.kind === 'file') {
      sub = esc(home(it.file.path.replace(/\/[^/]*$/, '')) || '/');
      kind = (it.file.dir ? '文件夹' : '文件') + ' · ' + esc(fmtDate(it.file.t));
    }
    else if (it.kind === 'calc') { name = '<span class="eq">=</span>' + it.html; mono = true; kind = '计算'; }
    else if (it.kind === 'cmd') { sub = it.sub || ''; kind = it.kdText || it.cmd.kindText || '命令'; }
    else if (it.kind === 'vcmd') kind = esc(it.vc.kd || '夏目');
    else if (it.kind === 'all') kind = '主搜索';
    else if (it.kind === 'ev') { sub = it.sub; kind = it.kdHTML; }
    else if (it.kind === 'ai') { sub = it.sub; kind = 'AI · 答案卡'; }
    else if (it.kind === 'search') kind = '网页搜索 · 默认网页应用';
    else if (it.kind === 'url') kind = '网址 · 默认网页应用';
    // 速查：正文列里再分两栏，左「写法」固定宽（前缀、直接打用等宽字），右「说明」（launcher.css 的 .r.help）
    // 速查里命令表的命令：名字整行放（长的有十几个字，160 宽放不下），组名放右边类别列，和命令那屏一样
    else if (it.kind === 'help' && it.wide) kind = it.whatHTML;
    else if (it.kind === 'help') name = '<span class="hs' + (it.mono ? ' mono' : '') + '">' + it.html + '</span><span class="hw">' + it.whatHTML + '</span>';
    const cls = 'r' + (it.h === TWO ? ' two' : '') + (it.kind === 'none' ? ' none' : '') + (it.kind === 'help' && !it.wide ? ' help' : '') + (it.armed ? ' cf' : '');
    return '<div class="' + cls + '" data-k="' + idx + '"' + (n >= 0 ? ' data-i="' + n + '"' : '') + ' style="--k:' + k + '">' +
      '<span class="ix"></span><span class="tx"><span class="nm tt' + (mono ? ' mono' : '') + '">' + name + '</span>' +
      (sub ? '<span class="sub">' + sub + '</span>' : '') + '</span><span class="kd">' + kind + '</span></div>';
  }

  function rebuild() {
    rows = [];
    pos = [];
    let y = 0;
    items.forEach((it, i) => { pos.push(y); y += it.h; if (it.kind !== 'hd' && it.kind !== 'gh' && it.kind !== 'none' && !isFlush(it) && !isHead(it) && !isReadonly(it)) rows.push(i); });
    const headed = items.length > 0 && isFlush(items[0]);          // 取色的色带顶着上边，不留 8
    const np = items.length > 0 && (isHead(items[0]) || items[0].kind === 'gh');   // 播放器「正在放」、命令那屏第一个组名：上面照样留 8，命令从它下面排
    lead = headed ? HD : np ? PAD + items[0].h : PAD;
    // 框高：从第一行起，能整个放下的都放进去
    const avail = LIST - lead - PAD;
    let used = 0;
    let i = headed || np ? 1 : 0;
    for (; i < items.length && used + items[i].h <= avail; i++) used += items[i].h;
    bodyH = items.length ? lead + used + PAD : 0;
    // 有右边一栏的屏（剪贴板）分左右两栏：框高只按左边列表算（右边在这个高度里显示），但至少 minRows 行高
    const side = mode && MODES[mode] && MODES[mode].side;
    const split = !!side;
    if (split && rows.length) bodyH = Math.max(bodyH, lead + side.minRows * ROW + PAD);

    $body.innerHTML =
      '<div class="col"><div class="vp"><div class="list">' + items.map(itemHTML).join('') + '</div></div>' +
      '<div class="sb"><i></i></div></div>' +
      (split ? '<div class="pv">' + side.html + '</div>' : '');
    $body.style.height = bodyH + 'px';
    $body.classList.toggle('bare', !headed);
    $body.classList.toggle('split', split);
    fitHits($body);   // 长名字的命中落在省略号后面：开头换成「…」（PRO-431）
  }

  // 第 t 行顶到吸顶组名下面时，列表往上挪多少；以及那时完整看得见的最后一行
  // 一行能选的都没有时（播放器那屏打了 130）：从「正在放」下面算起
  const offsetFor = (t) => (rows.length ? pos[rows[t]] : isHead(items[0]) ? items[0].h : 0) - lead;
  function lastVisible(t) {
    const bottom = offsetFor(t) + bodyH - PAD;
    let last = t;
    for (let n = t; n < rows.length; n++) {
      const i = rows[n];
      if (pos[i] + items[i].h <= bottom) last = n; else break;
    }
    return last;
  }

  function place() {
    const list = $body.querySelector('.list');
    if (!list) return;
    const off = offsetFor(top);
    list.style.transform = 'translateY(' + -off + 'px)';
    // 露不全的、被吸顶组名盖住的，都藏起来
    const lo = off + lead, hi = off + bodyH - PAD;
    list.querySelectorAll('[data-k]').forEach((e) => {
      const i = +e.dataset.k;
      const fits = (j) => j < items.length && pos[j] >= lo - (isFlush(items[j]) || isHead(items[j]) || (j === 0 && items[j].kind === 'gh') ? lead : 0) && pos[j] + items[j].h <= hi;
      e.classList.toggle('off', !fits(i));
    });
    list.querySelectorAll('.r.s').forEach((e) => e.classList.remove('s'));
    const cur = list.querySelector('.r[data-i="' + sel + '"]');
    if (cur) cur.classList.add('s');

    // 编号：这一屏看得见的行从上往下 1–9，对上 ⌘1–⌘9
    const last = rows.length ? lastVisible(top) : -1;
    list.querySelectorAll('.r[data-i]').forEach((e) => {
      const n = +e.dataset.i;
      e.firstChild.textContent = n >= top && n <= last && n - top < 9 ? String(n - top + 1) : '';
    });
    const sb = $body.querySelector('.sb');
    const vis = rows.length ? lastVisible(top) - top + 1 : 0;
    sb.style.display = rows.length > vis ? '' : 'none';
    if (rows.length > vis) {
      const len = bodyH - lead - PAD;
      sb.style.top = lead + 'px';
      sb.style.height = len + 'px';
      const thumb = sb.firstChild;
      thumb.style.height = (vis / rows.length * len).toFixed(1) + 'px';
      thumb.style.transform = 'translateY(' + (top / rows.length * len).toFixed(1) + 'px)';
    }
    hints();
    preview();
  }

  // 右边一栏（剪贴板的全文）：选中行变了就交给这一屏的 side.show 去填
  function preview() {
    const pv = $body.querySelector('.pv');
    if (!pv) return;
    const side = mode && MODES[mode] && MODES[mode].side;
    if (side) side.show(pv, rows.length ? items[rows[sel]] : null);
  }

  // 页头「做什么 · 在哪」（规范 P1）
  function header() {
    const q = $q.value.trim();
    let h;
    if (mode === 'cmds') h = ['命令', voice ? VOICE_HDR[voice.state] || '在听' : '全部'];
    else if (mode === 'events') h = ['打开', '日程'];
    else if (mode && MODES[mode] && MODES[mode].header) h = MODES[mode].header(q);
    else h = ['打开', q ? '全部' : '最近'];
    if (voice && mode !== 'cmds' && (voice.state === 'listen' || voice.state === 'wait')) h = [h[0], h[1] + ' · 在听'];
    $hdr.innerHTML = '<b>' + h[0] + '</b> · ' + h[1];
  }
  const VOICE_HDR = { check: '听到了', ack: '夏目在等你说完', listen: '在听', wait: '等你说', idle: '停听了' };

  // 底栏按键提示跟着选中的那一行变
  function hints() {
    const it = rows.length && sel >= 0 ? items[rows[sel]] : null;
    const k = (key, say) => '<em><b>' + key + '</b>' + say + '</em>';
    // Esc 先退一层：前缀里回到全部，主搜索有字时清空，空着才关；命令那屏 Esc 直接收起（见 keydown 的 Escape）。
    // 进了哪一屏（mode 不空）底栏都以 ek 结尾：插件的 hint(it, k, ek) 要把 ek 接在最后（launcher_ft_spec 逐屏查）
    const ek = k('Esc', mode === 'cmds' ? '收起' : mode ? '回到全部' : $q.value !== '' ? '清空' : '关');
    if (voice && voice.confirm && voice.state !== 'idle') {
      if (voice.state === 'prepare') { $hk.innerHTML = '<em>麦克风准备中</em>' + ek; return; }
      // 语音确认在听：写能说什么；收不回的那行写完整说法，带两次确认的写要手按；刚才没听懂的那句放最前面
      const w = voice.confirm, miss = voice.miss ? '<em>没听懂「' + esc(voice.miss) + '」</em>' : '';
      if (it && !voiceSafe(it) && !voiceSure(it)) {
        $hk.innerHTML = '<em><b class="w">↩</b> 手按才' + esc(it.cmd ? (it.cmd.verb || it.cmd.name) : '做') + '</em><em>说「' + esc(w.yes) + '」不算</em>' + k('「' + esc(w.no) + '」', ' 或 Esc');
      } else {
        const yes = it && !voiceSafe(it) ? w.sure : w.yes;
        $hk.innerHTML = miss + k('「' + esc(yes) + '」', ' 或 ↩') + k('「' + esc(w.no) + '」', ' 或 Esc');
      }
      return;
    }
    if (mode && MODES[mode] && MODES[mode].hints) { $hk.innerHTML = MODES[mode].hints(it, k, ek); return; }   // 这一屏整个自己写（取色）
    if (voice && voice.state !== 'idle' && (mode === 'cmds' || (it && !voiceSafe(it)))) {
      // 语音在听：收不回的那行写明要手按；别的写能说什么
      if (it && !voiceSafe(it)) {
        const two = it.kind === 'cmd' && it.cmd.confirm;
        $hk.innerHTML = '<em><b class="w">' + (two ? '↩ ↩' : '↩') + '</b> 手按' + (two ? '两次' : '') + '才' + esc(it.cmd ? (it.cmd.verb || it.cmd.name) : '结束') + '</em><em>说「执行」不算</em>';
      } else $hk.innerHTML = k('「执行」', ' 或 ↩') + k('「第几个」', ' 或 ⌘1–9') + k('「取消」', ' 或 Esc');
      return;
    }
    if (voice && mode === 'cmds') { $hk.innerHTML = k('↩', ' 执行') + k('「' + esc(voice.word || '夏目') + '」', ' 接着说') + k('Esc', ' 收起'); return; }
    let h;
    const kh = it && kinds[it.kind];
    if (!it) h = ek;
    else if (kh && kh.hint) h = kh.hint(it, k, ek);
    else if (it.kind === 'app' && it.app.pane) h = k('↩', '打开这一页') + k('⌘1–9', '直接打开') + ek;
    // 「c t f k m 空格 只搜一类」是用户 10-24 定的底栏，原样留着；PRO-431 只在后面加「? 速查」；进了屏（PRO-430）以 ek 结尾
    else if (it.kind === 'app') h = k('↩', '打开') + k('⌘↩', '在访达中显示') + k('⌘1–9', '直接打开') + (mode ? ek : k('c t f k m 空格', '只搜一类') + k('?', '速查'));
    else if (it.kind === 'calc') h = k('↩', '复制结果') + ek;
    else if (it.kind === 'url') h = k('↩', '在默认网页应用打开') + k('⌘C', '复制网址') + ek;
    // 主搜索里的文件行四组已经够宽，不写 Esc；进了「f 」那屏才补上
    else if (it.kind === 'file' && it.recent) h = k('↩', '打开') + k('⌘↩', '在访达中显示') + k('⌘C', '复制文件') + k('⌘1–9', '直接打开') + (mode ? ek : '');
    else if (it.kind === 'file') h = k('↩', '打开') + k('⌘↩', '在访达中显示') + (it.file.dir ? k('⌥↩', '在 Warp 打开') : k('⌘C', '复制路径')) + k('⌘1–9', '直接打开') + (mode ? ek : '');
    else if (it.armed) h = '<em><b class="w">↩</b>' + esc(it.cmd.confirm) + '</em>' + k('其他键', '取消') + k('Esc', '关');
    else if (it.kind === 'cmd' && it.cmd.hint) h = it.cmd.hint(it, k, ek);
    else if (it.kind === 'ev' && it.ev.link) h = k('↩', '入会 ' + esc(it.ev.linkKind)) + k('⌘↩', '在日历中打开') + (mode ? k('⌘C', '复制会议链接') : '') + ek;
    else if (it.kind === 'ev') h = k('↩', '在日历中打开') + ek;
    else if (it.kind === 'ai') h = k('↩', '问 DeepSeek') + k('⌘↩', '在 Claude 打开') + ek;
    else if (it.kind === 'cmd') h = k('↩', it.cmd.verb || '开始') + ek;
    else h = k('↩', '搜') + ek;
    $hk.innerHTML = h;
  }

  // 换了一批结果：列表和选中底色直接到位（不滑），框高照样过渡。
  // 'keep'（后台补进标签页、应用列表、日程这些，#164）：屏和搜索词都没变时，按行的 key 留在原来选中的那一项上，
  // 不管它在第一屏还是已经滚下去了，屏上的位置也尽量不动；原项没了、或者换了屏、改了字，从第一行开始。
  // 高亮和回车用的都是 sel，留住了就是同一项。
  // hold（语音，#191）：不按现在的选中留，按说话前记下的那一项留（spot()），搜索词要和那时一样
  let built = null;       // 上一批结果是按什么搜出来的 { mode, q }
  // 现在选中的是哪一项：{ key, nth 同一个 key 前面还有几行（两个同网址的标签页）, offset 离屏顶几行, mode, q 这批是按什么搜出来的 }
  function spot() {
    const key = built && rows.length && sel >= 0 && items[rows[sel]] ? items[rows[sel]].key : null;
    if (key == null) return null;
    let nth = 0;
    for (let n = 0; n < sel; n++) if (items[rows[n]].key === key) nth++;
    return { key, nth, offset: sel - top, mode: built.mode, q: built.q };
  }
  function update(first, hold) {
    const was = hold || spot();
    build();
    built = { mode, q: $q.value };
    rebuild();
    header();
    sel = 0; top = 0;
    // 取色「取之前」：刚进来一行都不选，回车就是取色；按 ↓ 进了列表才有选中行
    if (canNone()) sel = -1;
    decorate();
    if (was && first === 'keep' && was.mode === mode && was.q === $q.value) {
      let n = -1, firstHit = -1;
      for (let k = 0, seen = 0; k < rows.length; k++) {
        if (items[rows[k]].key !== was.key) continue;
        if (firstHit < 0) firstHit = k;
        if (seen++ === was.nth) { n = k; break; }
      }
      if (n < 0) n = firstHit;
      if (n >= 0) {
        sel = n;
        top = Math.max(0, n - Math.max(0, was.offset));
        while (top > 0 && lastVisible(top - 1) >= rows.length - 1) top--;   // 列表变短了：底下不留空
        while (sel > lastVisible(top) && top < sel) top++;
      }
    }
    // 删掉一条以后：留在原来的位置上，选中下一条
    if (typeof first === 'object' && first) {
      sel = Math.max(0, Math.min(rows.length - 1, first.sel));
      top = Math.max(0, Math.min(first.top, sel));
      while (sel > lastVisible(top) && top < sel) top++;
    }
    const list = $body.querySelector('.list');
    list.classList.add('snap');
    if (first === true) list.classList.add('enter');
    place();
    void list.offsetHeight;
    list.classList.remove('snap');
  }

  // 选中行往下走时停在倒数第二行，往上走时停在第二行，总能看到下一条
  function move(d) {
    if (!rows.length) return;
    sel = Math.max(canNone() ? -1 : 0, Math.min(rows.length - 1, sel + d));
    if (sel < 0) { top = 0; place(); return; }
    while (sel > lastVisible(top) - 1 && lastVisible(top) < rows.length - 1) top++;
    while (sel < top + 1 && top > 0) top--;
    place();
  }

  // 一行的名字（日志用）
  function rowName(it) {
    if (!it) return null;
    const kh = kinds[it.kind];
    if (kh && kh.name) return kh.name(it);
    if (it.app) return it.app.name;
    if (it.file) return it.file.path;
    if (it.cmd) return it.cmd.name;
    if (it.proc) return it.proc.name;
    if (it.ev) return '日程 ' + it.ev.title;
    if (it.kind === 'ai') return '问 DeepSeek';
    return it.value || it.hex || null;
  }

  // ⌘C 能复制东西的行：应用（路径）、网址、文件、计算、日程（标签页、历史、书签、剪贴板、汇率、颜色在各自插件里）
  const COPYABLE = new Set(['app', 'url', 'file', 'calc', 'ev']);   // 插件的行种类自己写 copyable
  function disarm() { clearTimeout(armTimer); if (armed) { armed = null; update('keep'); } }
  // 回车记了 enter，却一条消息都没发出去、面板也没变（#208 Mac 实测两次「有 enter 没 launch、面板还开着」）：
  // 记一行 enter.none，带停在哪一步（why），下一次 Mac 回报就能对上。命令屏切换、收不回的第一下这些本来就不发消息的也会记，无害
  let actWhy = null;
  function act(n, how) {
    if (spent) return;
    const p0 = posted;
    actWhy = 'end';
    actRun(n, how);
    if (posted === p0 + 1 && !spent) {   // 只发了 enter 那条日志
      const it = items[rows[n]];
      post({ type: 'log', ev: 'enter.none', why: actWhy, mode, sel: n, how: how || null, kind: it ? it.kind : null,
        hasPath: !!(it && it.app && it.app.path), armed: armed || null, gen });
    }
  }
  function actRun(n, how) {     // 这次呼出已经做过一件事（或已经收起）：连按回车、点了再按回车都只算一次（#165）
    // 详细日志：回车（点击、⌘1–9）那一刻输入框里是什么、选中第几行、那行是什么、列表一共几行
    const pick = items[rows[n]];
    post({ type: 'log', ev: 'enter', q: $q.value, mode, sel: n, how: how || null, rows: rows.length,
      kind: pick ? pick.kind : null, name: rowName(pick), first: rows.length ? rowName(items[rows[0]]) : null,
      apps: apps.length, sinceOpenMs: openedAt ? Math.round(performance.now() - openedAt) : null });
    if (mode && MODES[mode] && MODES[mode].before && MODES[mode].before(n, how)) { actWhy = 'before'; return; }   // 这一屏先看一眼（取色：没选中行、⌘R 是开始取色）
    const it = items[rows[n]];
    if (!it) { actWhy = 'no-row'; return; }
    // ⌘C 只复制：命令、开命令行、在网页里搜这些没东西可复制的行什么都不做（以前会照回车执行）
    const kh = kinds[it.kind];
    if (how === 'copy' && !COPYABLE.has(it.kind) && !(kh && kh.copyable)) { actWhy = 'copy-none'; return; }
    if (kh && kh.act) { actWhy = 'plugin'; kh.act(it, how); return; }
    if (it.kind === 'help') { actWhy = helpGo(it.help); return; }   // 速查：只带你过去
    if (it.kind === 'vcmd') { if (how !== 'copy') post({ type: 'voiceCmd', id: it.vc.id }); return; }
    if (it.kind === 'all') {   // 在全部里找：回主搜索，字带过去；说的「打开微信」去掉「打开」好对上应用名
      leaveMode(); $q.value = $q.value.replace(/^\s*(打开|启动|切到|切换到|开一下)\s*/, ''); if (voice) voice.last = $q.value; update(); return;
    }
    if (it.kind === 'cmd' && it.cmd.run) {
      // 收不回的：第一下只变样子，3 秒内再按一次才做
      if (it.cmd.confirm && !it.armed) {
        armed = it.key; update('keep');
        clearTimeout(armTimer); armTimer = setTimeout(disarm, 3000);
        return;
      }
      clearTimeout(armTimer); armed = null;
      it.cmd.run(it, how);
      return;
    }
    if (it.kind === 'ev') {
      // 有会议链接 ↩ 入会；⌘↩、没有链接时在日历里打开；⌘C 复制会议链接
      const e = it.ev;
      if (how === 'copy') { if (e.link) post({ type: 'copy', text: e.link }); return; }
      if (e.link && how !== 'reveal') post({ type: 'openURL', url: e.link });
      else post({ type: 'openURL', url: 'ical://ekevent/' + encodeURIComponent(e.id) + '?method=show&options=more' });
      return;
    }
    if (it.kind === 'ai') {
      const q = $q.value.trim();
      if (how === 'reveal') post({ type: 'openURL', url: 'https://claude.ai/new?q=' + encodeURIComponent(q) });
      else post({ type: 'ask', q });
      return;
    }
    if (it.kind === 'cmd') {
      setMode(it.cmd.mode); prefixKey = null; $q.value = ''; update();
      return;
    }
    if (it.kind === 'app') {
      actWhy = 'app';
      if (how === 'copy') post({ type: 'copy', text: it.app.path });
      else post({ type: 'open', path: it.app.path, bundleID: it.app.bundleID || null, reveal: how === 'reveal' && !it.app.pane });
    }
    else if (it.kind === 'url') post(how === 'copy' ? { type: 'copy', text: it.url } : { type: 'openURL', url: it.url });
    else if (it.kind === 'calc') post({ type: 'copy', text: it.value });
    else if (it.kind === 'file') {
      if (how === 'copy') post(it.recent ? { type: 'copyFile', path: it.file.path } : { type: 'copy', text: it.file.path });
      else if (how === 'terminalOpen') post({ type: 'terminalOpen', path: it.file.path });
      else post({ type: 'openPath', path: it.file.path, reveal: how === 'reveal' });
    }
    else if (it.kind === 'search') post({ type: 'search', q: $q.value.trim() });
  }

  // ---------------------------------------------------------------- 前缀
  function setMode(m) {
    mode = m;
    const p = Object.values(PREFIX).find((x) => x.mode === m) || MODES[m];
    $pre.textContent = p && p.label ? p.label : '';
    $pre.hidden = !p || !p.label;
    $q.placeholder = p ? (p.placeholder || '') : '搜索';
    if (m === 'events') post({ type: 'events' });
    if (m && MODES[m] && MODES[m].enter) MODES[m].enter();
  }

  function leaveMode() {
    leaveHooks.forEach((f) => f());   // 插件收尾（搜文件：停掉还没发出去的那次）
    setMode(null);
    prefixKey = null;
    noPrefix = null;
    decorate();
  }

  // 主搜索里框的开头像前缀就进那一屏：「t 关键词」进标签页；整框只有「?」（中文输入法打出来是「？」）进速查（PRO-431）。
  // ⌫ 退回后的那次（noPrefix）不算
  function takePrefix() {
    if (mode || noPrefix) return;
    const v = $q.value;
    const m = /^([a-z]) (.*)$/s.exec(v);
    if (m && PREFIX[m[1]]) { setMode(PREFIX[m[1]].mode); prefixKey = m[1]; $q.value = m[2]; }
    else if (/^[?？]$/.test(v) && MODES.help) { setMode('help'); prefixKey = v; $q.value = ''; }
  }
  // 速查里回车：进某个前缀的屏，或回主搜索把字填好（和打字一样走前缀识别、通知插件）
  function enterPrefix(c) {
    leaveMode();
    setMode(PREFIX[c].mode);
    prefixKey = c;
    $q.value = '';
    update();
    inputHooks.forEach((f) => f());
  }
  function fillMain(text) {
    leaveMode();
    $q.value = text;
    takePrefix();
    update();
    inputHooks.forEach((f) => f());
  }

  // 输入行左边的样子：插件的屏可以换（取色打出色值时把「›」换成小色块）；没有就是「›」、正文字体
  function decorate() {
    const d = mode && MODES[mode] && MODES[mode].decorate;
    if (d) { d($q, $sw, $p); return; }
    $sw.hidden = true;
    $p.hidden = !!voice;            // 语音命令模式：「›」换成在听的方块（chrome()）
    $q.classList.remove('mono');
  }

  // ---------------------------------------------------------------- 键盘、鼠标
  $q.addEventListener('paste', (e) => {
    const text = ((e.clipboardData && e.clipboardData.getData('text/plain')) || '').trim();
    const url = pastedURL($q.value, text, mode);
    if (!url || spent) return;                     // 不是网址：照常粘进去
    e.preventDefault();
    $q.value = text; update();                     // 框里显示一下粘的是什么（收起动画里看得到）
    post({ type: 'openURL', url });                // Lua：收起启动器，交给默认网页应用（open 网址）
  });
  $q.addEventListener('input', () => {
    cleared = null;
    liveOff();                     // 自己打字了：语音那层灰字收掉
    if (noPrefix && !$q.value.startsWith(noPrefix)) noPrefix = null;
    takePrefix();
    update();
    inputHooks.forEach((f) => f());   // 插件：打字之后（搜文件停手 120ms 再问 Lua）
  });
  $q.addEventListener('compositionstart', () => setIME('拼音', true));
  $q.addEventListener('compositionend', () => setIME(imeLabel));

  // 上一下回车做了什么（按住回车时接着做同一件事用）：{ key 那一行, mode 那一屏, how }；做完收起了、换了行或屏就不算
  let held = null;
  const selKey = () => (rows.length && sel >= 0 && items[rows[sel]] ? items[rows[sel]].key : null);
  document.addEventListener('keydown', (e) => {
    if (e.isComposing || e.keyCode === 229) return;   // 输入法还在选字，按键归输入法
    const k = e.key;
    if (armed && k !== 'Enter' && !['Meta', 'Shift', 'Alt', 'Control', 'CapsLock'].includes(k)) {
      e.preventDefault();
      disarm();
      if (k === 'Escape') post({ type: 'hide', why: 'Esc' });   // 预览 A：确认那一下 Esc 是关，别的键只算取消
      return;
    }
    if (k === 'ArrowDown' || (e.ctrlKey && k === 'n')) { e.preventDefault(); move(1); }
    else if (k === 'ArrowUp' || (e.ctrlKey && k === 'p')) { e.preventDefault(); move(-1); }
    else if (k === 'Enter') {
      e.preventDefault();
      // 按住回车（自动重复）：只有上一下发的是明说「不收起」（keep: true）的消息、而且还在同一行同一屏时才接着做
      // （播放器那屏的大声一点、小声一点）；打开、切标签页这些做完就收起的、进了别的屏的、
      // 收不回要按两下的（按住不能替你按第二下）、结束进程，都只算第一下
      if (e.repeat && !(held && !spent && !armed && held.mode === mode && selKey() === held.key)) return;
      const md = mode && MODES[mode];
      const how = e.repeat ? held.how : (md && md.enterHow && md.enterHow(e)) || (e.metaKey ? 'reveal' : e.altKey ? 'terminalOpen' : null);
      const key = selKey(), m0 = mode;
      keptPost = false;
      act(sel, how);
      held = keptPost && key != null && !spent && !armed && mode === m0 && selKey() === key ? { key, mode, how } : null;
    }
    else if (e.metaKey && /^[1-9]$/.test(k)) {
      // ⌘1–⌘9：直接对这一屏的第几行做回车的事
      e.preventDefault();
      const n = top + (+k) - 1;
      if (rows.length && n <= lastVisible(top)) { sel = n; place(); act(n, null); }
    }
    else if (e.metaKey && (k === 'c' || k === 'C') && $q.selectionStart === $q.selectionEnd) { e.preventDefault(); act(sel, 'copy'); }
    // ⌘/：进出速查（PRO-431）。认物理键 e.code，不看 e.key（输入法、键盘布局会改 key）；⌘⇧/ 是系统帮助菜单，不接
    else if (e.metaKey && e.code === 'Slash' && !e.shiftKey && !e.altKey && !e.ctrlKey) { e.preventDefault(); toggleHelp(); }
    else if (mode && MODES[mode] && MODES[mode].key && MODES[mode].key(e, sel)) e.preventDefault();   // 这一屏自己的键（取色的 ⌘R）
    else if (k === 'Backspace' && e.metaKey) {
      const selected = items[rows[sel]];
      if (selected && kinds[selected.kind]?.deletable) { e.preventDefault(); act(sel, 'delete'); }
    }
    else if (k === 'Backspace' && rows.length && sel >= 0 && kinds[items[rows[sel]].kind] && kinds[items[rows[sel]].kind].backspace
      && kinds[items[rows[sel]].kind].backspace(items[rows[sel]])) e.preventDefault();
    else if (k === 'Backspace' && mode && $q.value === '') {
      // 刚进前缀就按 ⌫：把「t 」还回输入框，回到主搜索（接着打字也不再进前缀，要进就删掉空格重打）
      e.preventDefault();
      const back = !prefixKey ? '' : /^[?？]$/.test(prefixKey) ? prefixKey : prefixKey + ' ';   // 速查是打「?」进来的：还回「?」
      leaveMode();
      $q.value = back;
      noPrefix = back || null;
      update();
    }
    else if (k === 'Escape') {
      // 先退一层：前缀 → 主搜索（清空）→ 有字就清空 → 空着才收起、还焦点
      e.preventDefault();
      if (mode === 'cmds') { post({ type: 'hide', why: 'Esc' }); return; }   // 命令那屏：Esc 直接收起（设计：「取消」或 Esc）
      if (mode || $q.value !== '') cleared = cleared || { q: $q.value, mode, prefixKey };
      if (mode) { leaveMode(); $q.value = ''; update(); }
      else if ($q.value !== '') { $q.value = ''; noPrefix = null; update(); }
      else post({ type: 'hide', why: 'Esc' });
    }
    else if (k === 'Tab') e.preventDefault();
  });

  $body.addEventListener('mousemove', (e) => {
    if (mouse && mouse.x === e.screenX && mouse.y === e.screenY) return;
    const first = !mouse;
    mouse = { x: e.screenX, y: e.screenY };
    if (first) return;   // 呼出后第一次只记位置：窗口亮出来盖到不动的鼠标下也会来一次（清单第 24 条）
    const r = e.target.closest('.r[data-i]');
    if (r && !r.classList.contains('off') && +r.dataset.i !== sel) { sel = +r.dataset.i; place(); }
  });
  $body.addEventListener('click', (e) => {
    const r = e.target.closest('.r[data-i]');
    if (!r || r.classList.contains('off')) return;
    if (armed && items[rows[+r.dataset.i]].key !== armed) { disarm(); return; }
    act(+r.dataset.i, e.metaKey ? 'reveal' : null);
  });
  const WHEEL_ROW_PX = 32;
  let wheelAcc = 0, lastWheelTime = 0;
  $body.addEventListener('wheel', (e) => {
    e.preventDefault();
    if (!rows.length || !e.deltaY) return;
    const d = Math.sign(e.deltaY);
    let steps = 1;
    if (e.deltaMode === 0) {
      if (e.timeStamp - lastWheelTime > 150 || wheelAcc * d < 0) wheelAcc = 0;
      lastWheelTime = e.timeStamp;
      wheelAcc += e.deltaY;
      steps = Math.min(3, Math.floor(Math.abs(wheelAcc) / WHEEL_ROW_PX));
      wheelAcc %= WHEEL_ROW_PX;   // 只留不足一行的余量，大幅惯性滚动不积欠行数
      if (!steps) return;
    } else {
      wheelAcc = 0;
    }
    if (d < 0) {
      top = Math.max(0, top - steps);
    } else {
      for (let i = 0; i < steps && lastVisible(top) < rows.length - 1; i++) top++;
    }
    sel = Math.max(top, Math.min(lastVisible(top), sel));
    place();
  }, { passive: false });
  // 点到框外面透明的地方，算点了别处
  document.addEventListener('mousedown', (e) => {
    if (!$win.contains(e.target)) post({ type: 'hide', why: '点了框外' });
  });
  // 焦点永远在输入框里
  $win.addEventListener('mousedown', (e) => { if (e.target !== $q) e.preventDefault(); });

  function setIME(label, temp) {
    if (!temp) imeLabel = label;
    if (voice && voice.state !== 'idle') return;   // 在听时底栏左边写「语音唤醒」
    $ime.textContent = label;
    $ime.classList.toggle('zh', label !== 'ABC');
  }

  // ---------------------------------------------------------------- 语音命令模式的样子和操作
  const $vsq = document.getElementById('vsq'), $vbar = document.getElementById('vbar'), $vg = document.getElementById('vg');
  function voiceIn(v) {
    voice = { state: v.state || 'check', cmds: Array.isArray(v.cmds) ? v.cmds : (voice && voice.cmds) || [], word: v.word || '夏目',
      last: v.query || '', secs: 0, still: !!v.still };
  }
  // 正在说的这一句：输入框里放整串（列表按它筛），字本身由上面那层画：定下的正文色、没定的灰色。
  // 说的可能是口令（执行、下一个、第 N 个），这几个字筛出来的列表只是临时的：第一个字出来时记下说话前选中的那一项
  // （voice.hold），口令认出来、或者这句撤回成空的时候按它回到原来的字和选中（#191）；认成搜索词（{ query }）就不用它了
  function liveSet(text, pending) {
    if (!text && !pending) { voiceBack(); return; }
    if (voice && !voice.hold && built && built.q === voice.last) voice.hold = spot() || 'none';
    $q.value = text + pending;
    $q.classList.add('vlive');
    $vg.hidden = false;
    $vg.innerHTML = esc(text) + (pending ? '<span class="pd">' + esc(pending) + '</span>' : '');
    update();
  }
  // liveOff 也把记下的选中丢掉：自己打字、换了一句搜索词、重新进命令屏、收起，都不再回到说话前那一项
  function liveOff() { if ($vg) { $vg.hidden = true; $vg.textContent = ''; } $q.classList.remove('vlive'); if (voice) voice.hold = null; }
  // 放回说话前的字和选中：「执行」这几个字不留在输入框里，选中回到说话前高亮的那一项（#191）。语音确认不往输入框写字，不用放
  function voiceBack() {
    const h = voice && voice.hold;
    liveOff();
    if (!voice || voice.confirm) return;
    if (h || $q.value !== voice.last) { $q.value = voice.last; update('keep', h && h !== 'none' ? h : null); }
  }
  function voiceDo(a, n, sure) {
    voiceBack();
    if (a === 'cancel') { post({ type: 'hide', why: 'voice' }); return; }
    if (a === 'clear') { $q.value = ''; voice.last = ''; update(); return; }
    if (a === 'down' || a === 'up') { move(a === 'down' ? 1 : -1); return; }
    let i = sel;
    if (a === 'pick') {
      i = top + (+n) - 1;
      if (!rows.length || n < 1 || i > lastVisible(top)) { post({ type: 'voice', ev: 'miss', n }); return; }
      sel = i; place();
    }
    if (i < 0 || !rows.length) { post({ type: 'voice', ev: 'empty', act: a }); return; }
    const it = items[rows[i]];
    if (!voiceSafe(it) && !(sure && voice.confirm && voiceSure(it))) { post({ type: 'voice', ev: 'refused', name: rowName(it) }); hints(); return; }   // 收不回的：只选中
    post({ type: 'voice', ev: 'used', act: a, name: rowName(it) });
    act(i, null);
  }
  // 页头、输入行左边的方块、倒数条、底栏左边
  function chrome() {
    const on = !!voice;
    $vsq.hidden = !on;
    if (on) $p.hidden = true; else decorate();
    $vsq.className = 'vsq' + (on && voice.state === 'listen' && !voice.still ? ' blink' : '') + (on && voice.state === 'idle' ? ' off' : '');
    const bar = on && voice.state === 'wait';
    $vbar.hidden = !bar;
    if (bar) {
      const i = $vbar.firstChild;
      i.style.transition = 'none'; i.style.width = '100%';
      void i.offsetWidth;
      if (!voice.still && voice.secs > 0) { i.style.transition = 'width ' + voice.secs + 's linear'; i.style.width = '0%'; }
    }
    $ime.textContent = on && voice.state !== 'idle' ? (voice.confirm ? '语音确认' : '语音唤醒') : imeLabel;
    $ime.classList.toggle('zh', on && voice.state !== 'idle' ? true : imeLabel !== 'ABC');
    if (on) { header(); hints(); }
  }

  // ---------------------------------------------------------------- 给 Lua 调的
  window.launcher = {
    // 应用列表（扫完、补拼音、装删应用）随时会来：留住选中的那一项（#164）
    setApps(list) { apps = list || []; update('keep'); },
    setUsage(map) { usage = map || {}; },
    setEvents(list) {
      events = Array.isArray(list) ? list : [];
      if (mode === 'events' || (!mode && !$q.value.trim())) update('keep');
    },
    open(o) {
      o = o || {};
      gen = o.gen === undefined ? null : o.gen; spent = false; held = null; quitAt = {};   // 新的一次呼出
      openedAt = performance.now();
      document.documentElement.classList.toggle('still', o.animate === false);
      // 外观固定深色（规范）；o.theme === 'light' 只在对照时用
      document.documentElement.dataset.theme = o.theme === 'light' ? 'light' : 'dark';
      // 从收起的样子重新开始：先无过渡地回到起点，下一帧再放弹出动画
      $win.dataset.state = '';
      $body.style.transition = 'none';
      document.documentElement.style.colorScheme = o.theme === 'light' ? 'light' : 'dark';
      running = o.running || [];
      if (o.usage) usage = o.usage;
      let start = null;                // 插件可以说「这次呼出直接进哪一屏、输入框里放什么」（取色回来）
      openHooks.forEach((f) => { const r = f(o); if (r && r.mode) start = r; });   // 插件那份（计时、快捷指令、保持唤醒……）
      voice = null; liveOff();
      if (o.voice) { voiceIn(o.voice); start = { mode: 'cmds', query: o.voice.query || '' }; }   // 叫「夏目」进来的：直接进命令那屏
      events = Array.isArray(o.events) ? o.events : [];
      elsewhere = Array.isArray(o.elsewhere) ? o.elsewhere : [];   // 速查「别处」那几行（PRO-431）
      front = o.front || null;
      clearTimeout(armTimer); armed = null;
      setIME(o.ime || 'ABC');
      // 取色回来：直接进取色那屏，带着取到的颜色（退回时是空的，停在「取之前」）
      const back = keepText(kept, o, start, Date.now()) ? kept : null;
      kept = null;
      setMode(start ? start.mode : back ? back.mode : null);
      prefixKey = back ? back.prefixKey : null; noPrefix = null;
      $q.value = start ? start.query || '' : back ? back.q : '';
      mouse = null;
      clearTimeout(enterTimer);
      enterTimer = setTimeout(() => { const l = $body.querySelector('.list'); if (l) l.classList.remove('enter'); }, 400);
      update(true);
      beatStart();             // 重开立即是新的时间（收着时没走）；已经开着又 open 也只留一个节拍
      // 预填搜索词（夏目语音没把握时把听到的话填进来；「k 名字」照样进结束进程那屏）
      if (o.query) { $q.value = o.query; $q.dispatchEvent(new Event('input')); }
      // 夏目语音认成「搜索」：预填后直接选中最后一行「在网页里搜」，回车就是去搜（不会打开对得上的应用）
      if (o.pick) { const n = rows.findIndex((i) => items[i].kind === o.pick); if (n >= 0) { sel = n; while (sel > lastVisible(top) - 1 && lastVisible(top) < rows.length - 1) top++; place(); } }
      void $win.offsetHeight;
      $body.style.transition = '';
      requestAnimationFrame(() => { $win.dataset.state = 'in'; });
      $q.focus();
      if (back) $q.select();   // 放回的字全选着：直接打字就替换
      chrome();
    },
    // keep：Lua 说这次是没做成事就收起的（Esc、热键、点了别处），留着这次的字
    close(o) {
      const now = $q.value !== '' || mode ? { q: $q.value, mode, prefixKey } : cleared;
      kept = o && o.keep && now ? Object.assign({ t: Date.now() }, now) : null;
      cleared = null;
      spent = true;          // 收起了：这次呼出不再执行任何东西
      $win.dataset.state = 'out'; clearTimeout(armTimer); armed = null; beatStop();
      voice = null; liveOff(); chrome();
      // 淡出放完再告诉 Lua 藏窗口（PRO-430）：Lua 自己按 60ms 算，起点比这里早，窗口会在半透明时就没了。
      // 动画关着（animate = false、减弱动态效果）没有 transitionend，马上说；Lua 那边另有兜底计时
      const n = ++closing;
      const cs = typeof getComputedStyle === 'function' ? getComputedStyle($win) : null;
      if (!cs || !(parseFloat(cs.transitionDuration) > 0)) { post({ type: 'closed' }); return; }
      const end = (e) => {
        if (e.target !== $win || e.propertyName !== 'opacity') return;   // 行自己的过渡也会冒上来
        $win.removeEventListener('transitionend', end);
        if (n === closing && $win.dataset.state === 'out') post({ type: 'closed' });   // 中途又呼出了就不算
      };
      $win.addEventListener('transitionend', end);
    },
    setIME,
    // 语音命令模式（Lua 的 listen.lua 经 launcher.lua M.voice 送来）：
    //   { enter, cmds, word, query }  已经开着时再叫「夏目」：进命令那屏
    //   { state, secs, still }        换样子（check / ack / listen / wait 带倒数秒数 / idle）
    //   { text, pending }             这一句正在说的字（定下的正文色、没定的灰色），列表跟着筛
    //   { query }                     说完一句、不是操作：填进输入框，选中第一行
    //   { act, n }                    操作：enter 执行 / pick 第几个 / down / up / clear 清空 / cancel 收起；先放回说之前的字
    //   语音确认（11-07，不换屏、不往输入框写字）：
    //   { confirm: { yes, no, sure }, state }  开始听「确定 / 算了」（底栏写这几个词）
    //   { act: 'enter', sure }        说了「确定」（sure：说的是「确定结束」这类完整说法，收不回的那行也做）
    //   { miss }                      没听懂的那句，写在底栏最前面
    //   { off: true }                 停听：回到平时的样子（只收语音确认，不碰命令那屏）
    voice(ev) {
      ev = ev || {};
      if (ev.off) { if (voice && voice.confirm) { voice = null; liveOff(); chrome(); decorate(); header(); hints(); } return; }
      if (ev.confirm) { voice = { state: 'listen', cmds: [], word: '夏目', last: $q.value, secs: 0, still: false, confirm: ev.confirm, miss: null }; decorate(); }
      if (ev.miss !== undefined && voice) voice.miss = ev.miss || null;
      if (ev.enter) { voiceIn(ev); setMode('cmds'); prefixKey = null; $q.value = ev.query || ''; liveOff(); update(); }
      if (!voice) return;
      if (ev.word) voice.word = ev.word;
      if (ev.text !== undefined) liveSet(ev.text || '', ev.pending || '');
      if (ev.query !== undefined && !ev.enter) {
        liveOff(); $q.value = ev.query; voice.last = ev.query; update();
        if (!voice.confirm) post({ type: 'voice', ev: 'filtered', q: ev.query, n: rows.length });   // 命令屏：筛出几行（0 行口令那边交给技能、DeepSeek）
      }
      if (ev.act) voiceDo(ev.act, ev.n, !!ev.sure);
      if (ev.state) { voice.state = ev.state; voice.secs = ev.secs || 0; voice.still = !!ev.still; voice.t0 = performance.now(); }
      chrome();
    },
  };

  // 日程的「还有 40 分钟」（和插件的，例如计时的「还剩」）每秒走一下：只换字，不重排列表。
  // 只在开着时走（PRO-527）：open 先刷一次再起 1 秒节拍，close 停掉；收着的时候页面里没有任何每秒的回调
  let beat = 0;
  function tick() {
    $body.querySelectorAll('[data-ev]').forEach((e) => { const [a, b] = e.dataset.ev.split(','); e.textContent = evRel(+a, +b); });
    tickHooks.forEach((f) => f($body));
  }
  function beatStop() { if (beat) { clearInterval(beat); beat = 0; } }
  function beatStart() { beatStop(); tick(); beat = setInterval(tick, 1000); }

  // ---------------------------------------------------------------- 给插件用的
  // 插件的 part.js 拼在这个文件后面（launcher/init.lua 拼页），里面调 window.launcherCore.register({...})：
  //   name                    名字（日志、查错用）
  //   commands: [命令]        进命令表（见 COMMANDS 上面的说明）
  //   modes: { 名字: {…} }    不走前缀的屏（见 MODES 上面的说明）
  //   prefixes: { 字母: { mode, label, placeholder, help } }   前缀（屏本身照样写在 modes 里：build、header、enter）；help 是速查里那一句说明
  //   help: [条目]            速查里的几行（见「速查」那一节：at 'type' 直接打 / 'keys' 按键 / 'cmd' 命令）
  //   main: { first, top, afterCalc, afterApps }  主搜索里的即时结果 (raw, q, 应用的结果) => { L.push(行) }，或 [序号, 函数]
  //   recentTop()             没打字时排在最上面的
  //   kinds: { 种类: {…} }    这种行怎么画、回车做什么、底栏写什么（见 kinds 上面的说明）
  //   open(o)                 每次呼出时，Lua 送来的 open 那段
  //   tick(body)              开着时每秒一次（呼出时先来一次；收着时不调）
  //   input()                 每次打字、刷新完列表以后
  //   leave()                 从前缀的屏退回主搜索时
  //   api: { 函数 }           并进 window.launcher，给 Lua 调（setTimers 这类）
  window.launcherCore = {
    ROW, TWO, HD, PAD, MAX, esc, match, marked, hm, pad2, isCJK, home, host, fmtDate, dayName, post,
    push: (it) => items.push(it), count: () => items.length, rows: () => rows.length,
    row: (n) => items[rows[n]],   // 这一屏第 n 个能选的行（只读看；白盒核对速查示例用）
    query: () => $q.value, setQuery: (v) => { $q.value = v; }, mode: () => mode, update: (how) => update(how), act: (n, how) => act(n, how),
    bodyH: () => bodyH, preview: () => preview(), where: () => ({ sel, top }),   // where 给 update(where()) 用：删掉一条后留在原处
    apps: () => apps, running: () => running, front: () => front,
    tabs: () => [],   // 开着的标签页（播放器认 B 站用）；插件 launcher-browser 起来后换成它读到的
    register(p) {
      (p.commands || []).forEach((c) => COMMANDS.push(c));
      COMMANDS.sort((a, b) => a.order - b.order);
      (p.help || []).forEach((h) => HELP.push(h));
      Object.assign(MODES, p.modes || {});
      Object.assign(PREFIX, p.prefixes || {});
      Object.entries(p.main || {}).forEach(([at, f]) => {
        const e = Array.isArray(f) ? { n: f[0], f: f[1] } : { n: 0, f };
        mainAt[at].push(e);
        mainAt[at].sort((a, b) => a.n - b.n);
      });
      if (p.recentTop) recentTop.push(p.recentTop);
      Object.assign(kinds, p.kinds || {});
      if (p.open) openHooks.push(p.open);
      if (p.tick) tickHooks.push(p.tick);
      if (p.input) inputHooks.push(p.input);
      if (p.leave) leaveHooks.push(p.leave);
      Object.assign(window.launcher, p.api || {});
    },
  };

  // 等插件的 part.js 都跑完（它们在这个文件后面）再起来、告诉 Lua 准备好了
  const boot = () => {
    setMode(null);
    update();
    $win.dataset.state = 'in';
    post({ type: 'ready' });
  };
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', boot);
  else boot();
})();

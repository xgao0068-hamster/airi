// 启动器 · 日常命令的网页那一块（插件 launcher-daily；Lua 那边在 daily.lua）。
// 2026-10-30 日常命令第一批（预览 A）：系统命令（收不回的要按两次 ↩）、保持唤醒、计时器（呼出时排最上面）、
// 运行快捷指令、截屏认字、时区换算、最新下载和最近截图。插件化重构 R5 从 launcher/launcher.js 原样搬出来，
// 经 window.launcherCore.register 接进核心：命令进主搜索「命令」组，即时结果排在核心留的位置上（main.top / main.afterApps / recentTop）。
(() => {
  'use strict';
  const L = window.launcherCore;
  const { esc, match, marked, hm, pad2, isCJK, post, ROW, TWO, MAX } = L;

  let timers = [];        // 正在走的计时（daily.lua）：[{id, label, sec, at（到点的时间，秒）}]
  let shortcuts = [];     // 「快捷指令」App 里的指令名
  let awake = null;       // 保持唤醒：null 没开；{till}，0 是一直开着
  let trashN;             // 废纸篓里几个项目：undefined 还没问，null 读不到
  let trashAsked = false;
  let recentFailed = false;
  let recentList = null;  // 最新下载、最近截图那屏：[{path, dir, t}]；null 是还没读到
  let tzHere = null;      // 这一次主搜索的时区结果（top 里算，afterApps 里排不置顶的那种）

  // ---------------------------------------------------------------- 时长、计时（daily.lua 的 durText 同一写法）
  const UNIT = [
    [/^(小时|个小时|个钟头|钟头|hours?|hrs?|h)(?![a-z])/i, 3600],
    [/^(分钟|分|minutes?|mins?|m)(?![a-z])/i, 60],
    [/^(秒钟|秒|seconds?|secs?|s)(?![a-z])/i, 1],
  ];
  // 从开头读时长，返回 {sec, rest}；一个单位都没有就是 null。半小时、半个小时也认
  function durOf(src) {
    let s = src.trim(), sec = 0, n = 0;
    const half = /^半(?:个)?小时/.exec(s);
    if (half) { sec = 1800; n = 1; s = s.slice(half[0].length).trim(); }
    for (;;) {
      const m = /^(\d+(?:\.\d+)?)\s*/.exec(s);
      if (!m) break;
      const after = s.slice(m[0].length);
      const u = UNIT.find(([re]) => re.test(after));
      if (!u) break;
      sec += parseFloat(m[1]) * u[1]; n++;
      s = after.slice(u[0].exec(after)[0].length).trim();
    }
    return n ? { sec: Math.round(sec), rest: s } : null;
  }
  function durText(sec) {
    sec = Math.round(sec);
    if (sec < 60) return sec + ' 秒';
    const h = Math.floor(sec / 3600), m = Math.floor(sec % 3600 / 60), x = sec % 60, out = [];
    if (h) out.push(h + ' 小时');
    if (m) out.push(m + (h ? ' 分' : ' 分钟'));
    if (x) out.push(x + ' 秒');
    return out.join(' ');
  }
  // 还剩多久：7:42、1:05:00
  function leftText(at) {
    const t = Math.max(0, Math.round(at - Date.now() / 1000));
    const h = Math.floor(t / 3600), m = Math.floor(t % 3600 / 60), x = t % 60;
    return (h ? h + ':' + pad2(m) : m) + ':' + pad2(x);
  }
  // 「25 分钟」「10m 收衣服」「计时 1 小时 30 分」：开头可以带「计时」，时长后面是说明。1 秒到 24 小时
  function timerOf(raw) {
    const s = raw.trim().replace(/^(?:倒计时|计时|定时|timer)\s*/i, '');
    const d = durOf(s);
    if (!d || d.sec < 1 || d.sec > 86400) return null;
    return { sec: d.sec, label: d.rest };
  }
  // 「保持唤醒 2 小时」
  function awakeOf(raw) {
    const m = /^(?:保持唤醒|bchx|caffeinate|awake|防休眠|不休眠)\s*(.+)$/i.exec(raw.trim());
    const d = m && durOf(m[1]);
    return d && !d.rest && d.sec >= 60 && d.sec <= 7 * 86400 ? d.sec : null;
  }

  // ---------------------------------------------------------------- 时区（用户 10-30 定：两种都列，第一行按「那个城市的几点」）
  // 本地时区取系统设置；城市先放常用的二十来个，认中文名、英文名和拼音
  const CITIES = [
    ['北京', 'Asia/Shanghai', 'beijing bj 中国 国内'], ['上海', 'Asia/Shanghai', 'shanghai'],
    ['香港', 'Asia/Hong_Kong', 'hongkong hk xianggang'], ['台北', 'Asia/Taipei', 'taipei taibei 台湾'],
    ['东京', 'Asia/Tokyo', 'tokyo dongjing 日本'], ['首尔', 'Asia/Seoul', 'seoul shouer 韩国'],
    ['新加坡', 'Asia/Singapore', 'singapore xinjiapo'], ['吉隆坡', 'Asia/Kuala_Lumpur', 'kualalumpur kl jilongpo 马来西亚'],
    ['迪拜', 'Asia/Dubai', 'dubai dibai'],
    ['墨尔本', 'Australia/Melbourne', 'melbourne moerben'], ['悉尼', 'Australia/Sydney', 'sydney xini'],
    ['布里斯班', 'Australia/Brisbane', 'brisbane bulisiban'], ['珀斯', 'Australia/Perth', 'perth posi'],
    ['奥克兰', 'Pacific/Auckland', 'auckland aokelan 新西兰'],
    ['伦敦', 'Europe/London', 'london lundun 英国'], ['巴黎', 'Europe/Paris', 'paris bali 法国'],
    ['柏林', 'Europe/Berlin', 'berlin bolin 德国'],
    ['纽约', 'America/New_York', 'newyork ny niuyue 美东'], ['芝加哥', 'America/Chicago', 'chicago zhijiage'],
    ['洛杉矶', 'America/Los_Angeles', 'losangeles la luoshanji 美西'], ['旧金山', 'America/Los_Angeles', 'sanfrancisco sf jiujinshan'],
    ['多伦多', 'America/Toronto', 'toronto duolunduo'], ['温哥华', 'America/Vancouver', 'vancouver wengehua'],
  ];
  const LOCAL_ZONE = (() => { try { return Intl.DateTimeFormat().resolvedOptions().timeZone; } catch (e) { return 'UTC'; } })();
  const localName = () => { const c = CITIES.find((x) => x[1] === LOCAL_ZONE); return c ? c[0] : '本地'; };
  function cityOf(w) {
    const s = w.toLowerCase().replace(/\s+/g, '');
    if (!s) return null;
    const c = CITIES.find(([n, , a]) => s === n || a.split(' ').includes(s));
    return c ? { name: c[0], zone: c[1] } : null;
  }
  const tzFmt = {};
  const WD = { Sun: '周日', Mon: '周一', Tue: '周二', Wed: '周三', Thu: '周四', Fri: '周五', Sat: '周六' };
  function partsIn(zone, ts) {
    const f = tzFmt[zone] || (tzFmt[zone] = new Intl.DateTimeFormat('en-US', { timeZone: zone, hourCycle: 'h23', year: 'numeric',
      month: 'numeric', day: 'numeric', hour: 'numeric', minute: 'numeric', weekday: 'short' }));
    const o = {};
    f.formatToParts(new Date(ts)).forEach((x) => { o[x.type] = x.value; });
    return { y: +o.year, mo: +o.month, d: +o.day, h: +o.hour % 24, mi: +o.minute, wd: WD[o.weekday] || '' };
  }
  const offsetMin = (zone, ts) => { const p = partsIn(zone, ts); return Math.round((Date.UTC(p.y, p.mo - 1, p.d, p.h, p.mi) - Math.floor(ts / 60000) * 60000) / 60000); };
  // 某个时区的「今天 h:mi」是哪一刻（夏令时由系统时区库管）
  function wallToTs(zone, h, mi) {
    const p = partsIn(zone, Date.now());
    const g = Date.UTC(p.y, p.mo - 1, p.d, h, mi);
    let ts = g - offsetMin(zone, g) * 60000;
    ts = g - offsetMin(zone, ts) * 60000;
    return ts;
  }
  const clockIn = (zone, ts) => { const p = partsIn(zone, ts); return { t: pad2(p.h) + ':' + pad2(p.mi), wd: p.wd }; };
  // 几点：15:00、3pm、3:30pm、下午3点、3点半、15点30分；光一个数字不算
  function clockOf(src) {
    const m = /^(上午|早上|早晨|中午|下午|傍晚|晚上|夜里|凌晨)?\s*(\d{1,2})(?:[:：](\d{2}))?\s*(am|pm|点半|点钟|点|时)?\s*(?:(\d{1,2})\s*分?)?$/i.exec(src.trim());
    if (!m || !(m[1] || m[3] || m[4])) return null;
    let h = +m[2], mi = m[3] ? +m[3] : m[4] === '点半' ? 30 : m[5] ? +m[5] : 0;
    if (m[3] && m[5]) return null;
    const ap = (m[4] || '').toLowerCase();
    if (ap === 'pm' || /下午|傍晚|晚上|夜里/.test(m[1] || '')) { if (h < 12) h += 12; }
    else if (m[1] === '中午') { if (h < 11) h += 12; }
    else if ((ap === 'am' || /上午|早上|早晨|凌晨/.test(m[1] || '')) && h === 12) h = 0;
    if (h > 23 || mi > 59 || ((ap === 'am' || ap === 'pm') && +m[2] > 12)) return null;
    return { h, mi };
  }
  const hmOf = (c) => pad2(c.h) + ':' + pad2(c.mi);
  function tzRow(key, name, sub, value) {
    return { kind: 'tz', h: TWO, key: 'tz:' + key, value, html: esc(name), sub: esc(sub) };
  }
  // 那边现在几点：「北京 13:44 · 周五」，第二行本地现在几点、差几小时
  function tzNow(c) {
    const now = Date.now(), r = clockIn(c.zone, now), here = clockIn(LOCAL_ZONE, now);
    const diff = (offsetMin(c.zone, now) - offsetMin(LOCAL_ZONE, now)) / 60;
    const say = diff === 0 ? '和这里一样' : c.name + '比这里' + (diff > 0 ? '快 ' : '慢 ') + Math.abs(diff) + ' 小时';
    return tzRow('now', c.name + ' ' + r.t + ' · ' + r.wd, localName() + '现在 ' + here.t + ' · ' + say, r.t);
  }
  // 返回 {top, rows}：top 是排在最上面（打了「时间」「现在」或带了几点），只打城市名时排在应用后面
  function tzOf(raw) {
    const s = raw.trim();
    if (!s || s.length > 24) return null;
    const m = /^(.+?)\s*(?:时间|现在几点了?|现在|几点了?|now|time)$/i.exec(s);
    let c = m && cityOf(m[1]);
    if (c) return { top: true, rows: [tzNow(c)] };
    c = cityOf(s);
    if (c) return (isCJK(s[0]) || s.length >= 4) ? { top: false, rows: [tzNow(c)] } : null;
    for (let i = 1; i < s.length; i++) {
      const a = s.slice(0, i), b = s.slice(i);
      let clk = clockOf(a), city = clk && cityOf(b);
      if (!city) { city = cityOf(a); clk = city && clockOf(b); }
      if (!city || !clk) continue;
      const here = localName(), rows = [];
      // 第一行：那个城市的这个钟点，换成这里
      const t1 = clockIn(LOCAL_ZONE, wallToTs(city.zone, clk.h, clk.mi));
      rows.push(tzRow('in', '= ' + t1.t + ' ' + here + ' · ' + t1.wd, city.name + ' ' + hmOf(clk) + ' 换成这里', t1.t));
      // 第二行：这里的这个钟点，换成那个城市（和这里同一个时区就不列）
      if (offsetMin(city.zone, Date.now()) !== offsetMin(LOCAL_ZONE, Date.now())) {
        const t2 = clockIn(city.zone, wallToTs(LOCAL_ZONE, clk.h, clk.mi));
        rows.push(tzRow('out', '= ' + t2.t + ' ' + city.name + ' · ' + t2.wd, here + ' ' + hmOf(clk) + ' 换成' + city.name, t2.t));
      }
      return { top: true, rows };
    }
    return null;
  }

  // ---------------------------------------------------------------- 命令
  // sys：交给 Lua 的 daily.lua；confirm 是收不回来的，第一下 ↩ 先变成「再按一次 ↩」（预览 A），值是确认时底栏写的字
  // 保持唤醒（sys: 'awake'）开着时这一行换成「关掉保持唤醒」，见 row()
  // order 是在核心命令表里的位置（和搬家前 COMMANDS 的顺序一样，同分时按它排）
  const QUIT_SKIP = /\/(Finder|Hammerspoon)\.app$/;
  const appName = (p) => { const a = L.apps().find((x) => x.path === p); return a ? a.name : p.split('/').pop().replace(/\.app$/, ''); };
  function quitNames(keepFront) {
    const front = L.front();
    return L.running().filter((p) => !QUIT_SKIP.test(p) && !(keepFront && p === front)).map(appName);
  }
  // 系统命令（和截屏认字）这一行：右边写「命令 · 系统」，↩ 交给 Lua；底栏「↩ 动词 ⌘1–9 直接执行」
  const run = (it) => post({ type: 'sys', cmd: it.cmd.sys, arg: it.cmd.arg });
  const hint = (it, k, ek) => it.cmd.confirm ? k('↩', it.cmd.sys === 'emptyTrash' ? '清空' : '退出') + k('⌘1–9', '直接执行') + ek
    : k('↩', it.cmd.verb || '执行') + k('⌘1–9', '直接执行') + ek;
  const sys = (c) => Object.assign(c, { kindText: '命令 · 系统', run: c.run || run, hint });
  function row(c, key, armedNow) {
    if (c.sys === 'awake') {
      // 开着：这一行换成「关掉保持唤醒」，第二行写还剩多久
      if (awake) return { kind: 'cmd', h: TWO, key, cmd: sys({ name: '关掉保持唤醒', sys: 'awakeOff', verb: '关掉' }), html: esc('关掉保持唤醒'),
        sub: awake.till ? '开着，还剩 <span data-at="' + awake.till + '">' + leftText(awake.till) + '</span>' : '开着，一直到关掉' };
      return { kind: 'cmd', h: TWO, key, cmd: sys({ name: '保持唤醒', sys: 'awakeOn', arg: 0, verb: '开始' }), html: esc('保持唤醒'),
        sub: '一直开到再执行一次「关掉保持唤醒」；可以带时长，例如「保持唤醒 2 小时」' };
    }
    let sub = '';
    if (c.sys === 'emptyTrash') {
      if (trashN === undefined && !trashAsked) { trashAsked = true; post({ type: 'trash' }); }
      sub = trashN === 0 ? '废纸篓是空的' : (typeof trashN === 'number' ? trashN + ' 个项目 · ' : '') + '清空后找不回来';
    } else if (c.sys === 'quitAll' || c.sys === 'quitOthers') {
      const names = quitNames(c.sys === 'quitOthers');
      const front = L.front();
      const keep = c.sys === 'quitOthers' && front && !QUIT_SKIP.test(front) ? '留下 ' + appName(front) + '，' : '';
      sub = names.length ? keep + '会退出 ' + names.length + ' 个：' + names.slice(0, 5).join('、') + (names.length > 5 ? '…' : '') + '；没存的会先问你' : '没有要退出的应用';
    }
    if (armedNow) {
      const say = c.sys === 'emptyTrash' ? '再按一次 ↩ 清空废纸篓' : '再按一次 ↩ ' + c.name;
      return { kind: 'cmd', h: TWO, key, cmd: c, html: esc(say), sub: esc(sub), armed: true };
    }
    return { kind: 'cmd', h: sub ? TWO : ROW, key, cmd: c, html: esc(c.name), sub: esc(sub) };
  }
  const COMMANDS = [
    { order: 0, name: '锁屏', alias: 'sp lock screen 锁 锁定 suoping', sys: 'lock', verb: '锁屏' },
    { order: 1, name: '睡眠', alias: 'sm sleep 休眠 shuimian', sys: 'sleep', verb: '睡眠' },
    { order: 2, name: '关显示器', alias: 'gxsq display off 关屏 熄屏 黑屏 guanxianshiqi xiping', sys: 'displaySleep', verb: '关显示器' },
    { order: 3, name: '清空废纸篓', alias: 'qkfzl empty trash 垃圾桶 qingkong feizhilou', sys: 'emptyTrash', confirm: '确认清空' },
    { order: 4, name: '打开废纸篓', alias: 'dkfzl open trash 垃圾桶 dakai feizhilou', sys: 'openTrash', verb: '打开' },
    { order: 5, name: '推出所有磁盘', alias: 'tcsycp eject 推出 弹出 磁盘 u盘 移动硬盘 tuichu cipan', sys: 'eject', verb: '推出' },
    { order: 6, name: '隐藏其他应用', alias: 'ycqtyy hide others 隐藏 yincang qita', sys: 'hideOthers', verb: '隐藏' },
    { order: 7, name: '退出全部应用', alias: 'tcqbyy quit all 退出 全部 关掉 tuichu quanbu', sys: 'quitAll', confirm: '确认退出' },
    { order: 8, name: '退出全部应用，留下前台的', alias: 'quit others 退出 其他 tuichu qita', sys: 'quitOthers', confirm: '确认退出' },
    { order: 9, name: '保持唤醒', alias: 'bchx caffeinate awake keep 不睡 防休眠 不休眠 baochihuanxing', sys: 'awake' },
    { order: 9.5, name: '同步配置', alias: 'tbpz sync config 同步 装机 更新配置 拉配置 tongbu peizhi zhuangji', sys: 'syncConfig', verb: '同步' },
    { order: 10, name: '截屏认字', alias: 'jprz ocr 认字 识别文字 文字识别 jieping renzi', ocr: true, verb: '开始框选', run: () => post({ type: 'ocr' }) },
    { order: 11, name: '最新下载', alias: 'zxxz downloads download 下载 xiazai latest', mode: 'dl', verb: '列出' },
    { order: 13, name: '最近截图', alias: 'zjjt screenshots screenshot 截图 截屏 jietu', mode: 'shots', verb: '列出' },
  ].map((c) => (c.sys || c.ocr ? Object.assign(sys(c), { row }) : c));

  // 正在走的计时：呼出不打字时排最上面（预览 A）
  function timerRow(t) {
    return { kind: 'timer', h: TWO, key: 'tm:' + t.id, timer: t, html: esc(t.label || '计时 ' + durText(t.sec)),
      sub: '还剩 <span data-at="' + t.at + '">' + leftText(t.at) + '</span>' };
  }

  // 最新下载、最近截图那屏
  function buildRecent(raw, q, mode) {
    if (recentFailed) { L.push({ kind: 'none', h: ROW, html: '读取下载文件夹失败' }); return; }
    if (!recentList) { L.push({ kind: 'none', h: ROW, html: '在读…' }); return; }
    const list = recentList.map((f) => ({ f, name: f.path.split('/').pop() }))
      .map((x) => ({ ...x, m: q ? match(x.name, q) : null })).filter((x) => !q || x.m);
    list.slice(0, MAX).forEach((x) => L.push({ kind: 'file', h: TWO, file: x.f, key: 'f:' + x.f.path, html: marked(x.name, x.m), recent: true }));
    if (!L.count()) L.push({ kind: 'none', h: ROW, html: recentList.length ? '没有对得上的文件' : mode === 'dl' ? '下载文件夹是空的' : '截图文件夹里没有截图' });
  }
  const enterRecent = (which) => () => { recentFailed = false; recentList = null; post({ type: 'recent', which }); };

  L.register({
    name: 'daily',
    commands: COMMANDS,
    // 速查（PRO-431）：kind 是填进主搜索后第一行该是哪种，白盒拿它核对示例还对得上
    help: [
      { at: 'type', order: 20, say: '25m 收衣服', what: '计时，到点夏目说一句', fill: '25m 收衣服', kind: 'timernew', alias: 'jishi 计时 倒计时 定时 timer' },
      { at: 'type', order: 30, say: '北京 3pm', what: '时区换算，两个方向都行', fill: '北京 3pm', kind: 'tz', alias: 'shiqu 时区 时差 几点' },
      { at: 'type', order: 35, say: '保持唤醒 2 小时', what: '到点自动关', fill: '保持唤醒 2 小时', kind: 'cmd', alias: 'baochihuanxing 不睡 caffeinate' },
      { at: 'cmd', order: 91, say: '快捷指令的名字', what: '运行快捷指令（字母要打两个以上）', alias: 'kuaijiezhiling shortcuts 快捷指令' },
    ],
    modes: {
      dl: { label: '最新下载', placeholder: '打字按文件名筛', build: (raw, q) => buildRecent(raw, q, 'dl'), header: () => ['打开', '下载'], enter: enterRecent('downloads') },
      shots: { label: '最近截图', placeholder: '打字按文件名筛', build: (raw, q) => buildRecent(raw, q, 'shots'), header: () => ['打开', '截图'], enter: enterRecent('shots') },
    },
    main: {
      // 应用前面：计时、保持唤醒、问「几点」的时区
      top(raw) {
        const tmr = timerOf(raw);
        if (tmr) {
          const at = Date.now() / 1000 + tmr.sec;
          L.push({ kind: 'timernew', h: TWO, key: 'timernew', sec: tmr.sec, label: tmr.label,
            html: esc('计时 ' + durText(tmr.sec) + (tmr.label ? ' · ' + tmr.label : '')), sub: esc(hm(at) + ' 到 · 到点夏目说一句，并弹系统通知') });
        } else if (/^(?:计时|倒计时|定时|timer|jishi|djs)$/i.test(raw)) {
          // 光打「计时」：给一行说怎么打（none 行排在第一会被滚出去，所以用一行能选中、↩ 不做事的）
          L.push({ kind: 'tip', h: TWO, key: 'tip:timer', html: esc('计时'), sub: esc('接着打时长开始计时，例如 25 分钟、10m 收衣服') });
        }
        const aw = awakeOf(raw);
        if (aw) L.push({ kind: 'cmd', h: TWO, key: 'cmd:awakeFor', cmd: sys({ name: '保持唤醒 ' + durText(aw), sys: 'awakeOn', arg: aw, verb: '开始' }),
          html: esc('保持唤醒 ' + durText(aw)), sub: esc('到 ' + hm(Date.now() / 1000 + aw) + ' 自动关') });
        tzHere = tmr ? null : tzOf(raw);
        if (tzHere && tzHere.top) tzHere.rows.forEach((r) => L.push(r));
      },
      // 应用后面：快捷指令（字母要两个以上，免得打一个字母冒出一串）、只打了城市名的时区
      afterApps(raw, q) {
        if (q.length >= 2 || isCJK(q[0])) {
          shortcuts.map((n) => ({ n, m: match(n, q) })).filter((y) => y.m && y.m.tier >= 2)
            .sort((p, r) => r.m.tier - p.m.tier).slice(0, 5)
            .forEach((y) => L.push({ kind: 'sc', h: ROW, key: 'sc:' + y.n, name: y.n, html: marked(y.n, y.m) }));
        }
        if (tzHere && !tzHere.top) tzHere.rows.forEach((r) => L.push(r));
      },
    },
    recentTop() { timers.forEach((t) => L.push(timerRow(t))); },
    kinds: {
      timernew: { html: (it) => ({ sub: it.sub, kind: '计时器' }), hint: (it, k, ek) => k('↩', '开始') + ek,
        act: (it) => post({ type: 'timer', sec: it.sec, label: it.label }), name: (it) => '计时 ' + it.sec },
      tip: { html: (it) => ({ sub: it.sub, kind: '计时器' }), hint: (it, k, ek) => k('打时长', '开始计时') + ek, act: () => {}, name: () => null },
      timer: { html: (it) => ({ sub: it.sub, kind: esc(hm(it.timer.at) + ' 到') }), hint: (it, k, ek) => k('↩', '加 5 分钟') + k('⌫', '取消这个') + ek,
        act: (it) => post({ type: 'timerAdd', id: it.timer.id, sec: 300 }), name: (it) => '计时 ' + it.timer.id,
        // 主搜索、没打字时 ⌫：取消选中的这个计时
        backspace: (it) => { if (L.mode() || L.query() !== '') return false; post({ type: 'timerCancel', id: it.timer.id }); return true; } },
      sc: { html: () => ({ kind: '快捷指令' }), hint: (it, k, ek) => k('↩', '运行') + k('⌘1–9', '直接运行') + ek,
        act: (it) => post({ type: 'shortcut', name: it.name }), name: (it) => '快捷指令 ' + it.name },
      tz: { html: (it) => ({ sub: it.sub, mono: true, kind: '时区' }), hint: (it, k, ek) => k('↩', '复制') + k('⌘1–9', '复制那一行') + ek,
        act: (it) => post({ type: 'copy', text: it.value }), copyable: true },
    },
    open(o) {
      timers = Array.isArray(o.timers) ? o.timers : [];
      if (Array.isArray(o.shortcuts)) shortcuts = o.shortcuts;
      awake = o.awake && typeof o.awake === 'object' ? o.awake : null;
      trashN = undefined; trashAsked = false;
    },
    // 计时、保持唤醒的「还剩」每秒走一下：只换字，不重排列表
    tick(body) { body.querySelectorAll('[data-at]').forEach((e) => { e.textContent = leftText(+e.dataset.at); }); },
    api: {
      setTimers(list) {
        timers = Array.isArray(list) ? list : [];
        if (!L.mode() && !L.query().trim()) L.update('keep');
      },
      setShortcuts(list) { shortcuts = Array.isArray(list) ? list : []; if (!L.mode() && L.query().trim()) L.update('keep'); },
      setTrash(o) { trashN = o && typeof o.n === 'number' ? o.n : null; if (!L.mode() && L.query().trim()) L.update('keep'); },
      setAwake(o) { awake = o && typeof o === 'object' ? o : null; if (!L.mode() && L.query().trim()) L.update('keep'); },
      setRecent(o) {
        const mode = L.mode();
        if (!o || (o.which === 'downloads') !== (mode === 'dl') || !(mode === 'dl' || mode === 'shots')) return;
        recentFailed = !!o.failed;
        recentList = Array.isArray(o.list) ? o.list : [];
        L.update('keep');
      },
    },
  });
})();

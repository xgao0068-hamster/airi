// 启动器 · 播放器的网页那一块（插件 launcher-player；Lua 那边在 player.lua）。2026-10-30 控制本机播放器：
// m 空格那屏、主搜索里的播放命令和「音量 40」。插件化重构 R6 从 launcher/launcher.js 原样搬出来。
// player：交给 Lua 的 player.lua（控谁由 Lua 挑）；主搜索里 ↵ 后收起，播放器那屏 ↵ 后不收起
(() => {
  'use strict';
  const L = window.launcherCore;
  const { esc, match, post, ROW, TWO } = L;

  let player = null;      // 播放器状态（player.lua 的 view）：{target, name, playing, title, artist, album, video, source, vol, muted}；null 是还没读到

  // 主搜索里的播放命令：↩ 交给 Lua、收起
  const run = (it) => post({ type: 'player', cmd: it.cmd.player, arg: it.cmd.arg });
  const hint = (it, k, ek) => k('↩', '执行') + ek;
  const cmd = (c) => Object.assign(c, { run, hint });
  const COMMANDS = [
    { order: 14, name: '播放 / 暂停', alias: '播放 暂停 bf zt play pause bofang zanting', player: 'toggle' },
    { order: 15, name: '下一首', alias: 'xys next 下一曲 切歌 xiayishou', player: 'next' },
    { order: 16, name: '上一首', alias: 'sys prev previous 上一曲 shangyishou', player: 'prev' },
    { order: 17, name: '大声一点', alias: 'dsyd louder volume up 音量 大点 dashengyidian', player: 'louder' },
    { order: 18, name: '小声一点', alias: 'xsyd quieter volume down 音量 小点 xiaoshengyidian', player: 'quieter' },
    { order: 19, name: '静音 / 取消静音', alias: 'jy mute unmute 静音 jingyin', player: 'mute' },
  ].map(cmd);

  // ---------------------------------------------------------------- 播放器（m 空格）
  // 第一行是「正在放」（两行，不可选中），下面是命令；打纯数字（或 音量 40）是「音量调到 N」。视频在放时只列暂停和音量。
  // 主搜索里只认「音量 40」「yl 40」这种写法（bare 为 false），播放器那屏直接打 40 也行
  function volumeOf(raw, bare) {
    const m = (bare ? /^(?:(?:音量|yl|vol|volume)\s*)?(\d{1,3})\s*%?$/i : /^(?:音量|yl|vol|volume)\s*(\d{1,3})\s*%?$/i).exec(raw);
    return m && +m[1] <= 100 ? +m[1] : null;
  }
  // 网页应用里在放的视频，开着的标签页里有 B 站就算哔哩哔哩
  function videoLabel(pv) {
    const s = pv.source || '哔哩哔哩';
    if (s === '哔哩哔哩') return s;
    const hint = /bilibili|哔哩哔哩/i.test([pv.title, pv.artist, pv.album].join(' ')) || L.tabs().some((t) => /bilibili\.com/.test(t.url || ''));
    return hint ? '哔哩哔哩' : s + ' 里的视频';
  }
  function playerName(c, pv) {
    if (c.player === 'toggle') return !pv.target ? '播放' : pv.playing ? '暂停' : '播放';
    return c.name;
  }
  function playerHint(c, pv) {
    if (c.player === 'toggle' && !pv.target) return '先打开网易云音乐';
    if (c.player === 'louder') return '+10';
    if (c.player === 'quieter') return '−10';
    if (c.player === 'volume') return pv.vol == null ? '' : '现在 ' + pv.vol;
    if (c.player === 'mute') return pv.muted ? '现在静音' : '';
    return '';
  }
  function buildPlayer(raw, q) {
    const pv = player || {};
    L.push({ kind: 'np', h: TWO + 9 });   // 两行 56 + 下面 1px 细线 + 空 8
    const pc = (c) => L.push({ kind: 'pcmd', h: ROW, key: 'pc:' + c.player, cmd: c, html: esc(playerName(c, pv)), right: playerHint(c, pv) });
    if (/^\d+\s*%?$/.test(raw) || /^(?:音量|yl|vol|volume)\s*\d/i.test(raw)) {
      const n = volumeOf(raw, true);
      if (n === null) L.push({ kind: 'none', h: ROW, html: '音量是 0 到 100' });
      else pc({ name: '音量调到 ' + n, player: 'volume', arg: n });
      return;
    }
    let list = COMMANDS.filter((c) => c.player);   // 本插件的命令（主搜索的「音量调到 N」不在里面）
    if (pv.video) list = list.filter((c) => c.player !== 'next' && c.player !== 'prev');
    if (q) list = list.filter((c) => match(playerName(c, pv) + ' ' + c.name + ' ' + c.alias, q));
    list.forEach(pc);
    if (!list.length) L.push({ kind: 'none', h: ROW, html: '没有这个命令；打数字调音量' });
  }
  function npHTML(idx) {
    const pv = player;
    let sq = 'none', name, sub = '', state = '';
    if (!pv) name = '在读…';
    else if (!pv.target) { name = '没有在放的'; sub = '打「播放」会打开网易云音乐'; }
    else {
      sq = pv.playing ? 'on' : 'off';
      state = pv.playing ? '在放' : '已暂停';
      if (pv.video) { name = videoLabel(pv) + ' · ' + state; sub = pv.title || '视频只能暂停和调音量'; }
      else if (pv.title) { name = pv.title; sub = [pv.artist, pv.album].filter(Boolean).join(' · '); }
      else { name = pv.name + ' · ' + state; sub = '读不到歌名'; }
    }
    let right = '', bar = '';
    if (pv) {
      const vol = pv.vol == null ? '音量调不了' : pv.muted ? '静音' : '音量 ' + pv.vol;
      right = (state ? state + ' · ' : '') + vol;
      if (pv.vol != null) bar = '<i class="vb"><i style="width:' + (pv.muted ? 0 : pv.vol) + '%"></i></i>';
    }
    return '<div class="r two np" data-k="' + idx + '" style="--k:0"><span class="ix"><i class="pl ' + sq + '"></i></span>' +
      '<span class="tx"><span class="nm tt">' + esc(name) + '</span>' + (sub ? '<span class="sub">' + esc(sub) + '</span>' : '') + '</span>' +
      '<span class="kd">' + esc(right) + bar + '</span></div>';
  }


  L.register({
    name: 'player',
    commands: COMMANDS.concat([{ order: 20, name: '播放器', alias: 'player music 音乐 网易云音乐 控制 yl 音量 volume bofangqi', mode: 'player' }]),
    prefixes: { m: { mode: 'player', label: '播放器', placeholder: '打命令，或打数字调音量', help: '控制正在放的歌和视频' } },
    // 速查（PRO-431）：kind 是填进主搜索后第一行该是哪种，白盒拿它核对示例还对得上
    help: [{ at: 'type', order: 40, say: '音量 40', what: '调系统音量', fill: '音量 40', kind: 'cmd', alias: 'yinliang volume yl' }],
    modes: {
      player: { build: buildPlayer, header: () => ['控制', player ? esc(player.name) : '播放器'], enter: () => post({ type: 'player' }) },
    },
    main: {
      // 音量 40、yl 40：直接调系统音量（排在汇率后面）
      afterCalc: [2, (raw) => {
        const vn = volumeOf(raw, false);
        if (vn !== null) L.push({ kind: 'cmd', h: ROW, key: 'cmd:volume', cmd: cmd({ name: '音量调到 ' + vn, player: 'volume', arg: vn }), html: esc('音量调到 ' + vn) });
      }],
    },
    kinds: {
      np: { head: true, render: (it, idx) => npHTML(idx) },
      pcmd: { html: (it) => ({ kind: esc(it.right) }), hint: (it, k, ek) => k('↩', '执行') + k('⌘1–9', '直接执行') + ek,
        act: (it) => {
          post({ type: 'player', cmd: it.cmd.player, arg: it.cmd.arg, keep: true });
          if (it.cmd.player === 'volume') { L.setQuery(''); L.update(); }
        } },
    },
    api: {
      setPlayer(v) { player = v && typeof v === 'object' ? v : null; if (L.mode() === 'player') L.update('keep'); },
    },
  });
})();

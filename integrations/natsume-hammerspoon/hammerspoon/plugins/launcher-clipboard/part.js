// 启动器 · 剪贴板历史的网页那一块（插件 launcher-clipboard；Lua 那边在 init.lua）。c 空格：左边列表，右边选中那条的全文（图片是缩略图）。
// 主搜索不搜剪贴板（用户 10-25 定）。左右两栏的样式在核心的 launcher.css（.split、.pv）。插件化重构 R8 从 launcher/launcher.js 原样搬出来。
(() => {
  'use strict';
  const L = window.launcherCore;
  const { esc, hm, dayName, post, ROW, HD, MAX } = L;
  const CLIP_MIN_ROWS = 5; // 剪贴板那屏列表区至少 5 行高，右边全文不至于太挤

  let clips = [];         // 剪贴板，新的在前：[{id, kind: text|image|file, text, len, lines, files, w, h, src, app, t}]
  let thumbs = {};        // 图片缩略图：id → data URL（选中时才向 Lua 要）

  // 剪贴板：只认连着的（几个词都要有），按时间排，不按分数；长文和代码散开匹配大多是巧合
  function searchClips(q) {
    const words = q.split(' ').filter(Boolean);
    return clips.filter((c) => { const t = (c.text || '').toLowerCase(); return words.every((w) => t.includes(w)); });
  }
  function clipTitle(c) {
    if (c.kind === 'image') return '图片 · ' + c.w + ' × ' + c.h;
    if (c.kind === 'file') {
      const f = c.files || [];
      const name = (f[0] || '').split('/').pop();
      return '文件 · ' + name + (f.length > 1 ? ' 等 ' + f.length + ' 个' : '');
    }
    return (c.text || '').replace(/\s+/g, ' ').trim();
  }
  function clipRow(c, inMain) {
    const when = dayName(c.t) === '今天' ? hm(c.t) : dayName(c.t) + ' ' + hm(c.t);
    return { kind: 'clip', h: ROW, clip: c, key: 'c:' + c.id, html: esc(clipTitle(c).slice(0, 300)),
      right: inMain ? '剪贴板 · ' + when : when };
  }

  // 剪贴板右边：选中那条的全文。只画整行，放不下的最后一行写「还有 N 行」
  function preview(pv, it) {
    const bodyH = L.bodyH();
    const box = pv.querySelector('.pvc'), more = pv.querySelector('.more'), meta = pv.querySelector('.meta');
    more.textContent = '';
    if (!it || it.kind !== 'clip') { box.innerHTML = ''; meta.textContent = ''; return; }
    const c = it.clip;
    const bits = [];
    if (c.kind === 'image') {
      bits.push('图片', c.w + ' × ' + c.h);
      box.innerHTML = thumbs[c.id] ? '<img class="pic" src="' + thumbs[c.id] + '" alt="">' : '';
      if (!(c.id in thumbs)) { thumbs[c.id] = ''; post({ type: 'thumb', id: c.id }); }
      const pic = box.querySelector('.pic');
      if (pic) pic.style.maxHeight = Math.max(40, bodyH - HD - 4 - 52 - 8) + 'px';
    } else {
      const url = /^https?:\/\/\S+$/.test((c.text || '').trim());
      if (c.kind === 'file') bits.push('文件', (c.files || []).length + ' 个');
      else bits.push(url ? '网址' : '文字', c.lines + ' 行');
      box.innerHTML = '<pre></pre>';
      box.firstChild.textContent = c.text || '';
    }
    if (c.app) bits.push('来自 ' + c.app);
    bits.push(dayName(c.t) + ' ' + hm(c.t));
    meta.textContent = bits.join(' · ');
    // 量一下：全文高出可用高度时，只留整行，最后一行换成「还有 N 行」
    const pre = box.querySelector('pre');
    if (!pre) return;
    const lh = parseFloat(getComputedStyle(pre).lineHeight);
    const avail = bodyH - HD - 4 - meta.offsetHeight - 16;   // 全文上留 4，底下说明行上下各 8
    const total = Math.round(pre.scrollHeight / lh);
    const fit = Math.max(1, Math.floor(avail / lh));
    if (total > fit) {
      pre.style.maxHeight = (fit - 1) * lh + 'px';
      more.textContent = '还有 ' + (total - fit + 1 + (c.len > c.text.length ? '+' : '')) + ' 行';
    } else pre.style.maxHeight = '';
  }

  L.register({
    name: 'clipboard',
    prefixes: { c: { mode: 'clip', label: '剪贴板', help: '剪贴板历史，右边看全文' } },
    help: [{ at: 'keys', order: 40, say: '⌘⌫', what: '删掉这一条（c 空格）', alias: 'shanchu 删除 剪贴板' }],   // 速查（PRO-431）
    modes: {
      clip: {
        build(raw, q) {
          const list = q ? searchClips(q) : clips;
          list.slice(0, MAX).forEach((c) => L.push(clipRow(c, false)));
          if (!L.count()) L.push({ kind: 'none', h: ROW, html: clips.length ? '没有对得上的记录' : '还没有记录，复制点东西再来' });
        },
        header: () => ['粘贴', '剪贴板'],
        side: {
          minRows: CLIP_MIN_ROWS,
          html: '<div class="hd">全文</div><div class="pvc"></div><div class="more"></div><div class="meta"></div>',
          show: preview,
        },
      },
    },
    kinds: {
      clip: {
        html: (it) => ({ kind: esc(it.right) }),
        hint: (it, k, ek) => k('↩', '粘贴') + k('⌘C', '只复制') + k('⌘⌫', '删掉') + ek,
        name: (it) => '剪贴板 ' + it.clip.id,
        act: (it, how) => post({ type: how === 'copy' ? 'clipCopy' : how === 'delete' ? 'clipDelete' : 'clipPaste', id: it.clip.id }),
        copyable: true,
        deletable: true,
      },
    },
    api: {
      setClips(list) {
        clips = Array.isArray(list) ? list : [];
        if (L.mode() === 'clip') L.update('keep');   // 重载后先打了「c 空格」、记录晚一拍才到（#207 ready 分片）：当场重画
      },
      addClip(c) {
        clips = clips.filter((x) => x.id !== c.id && !(c.kind !== 'image' && x.kind === c.kind && x.text === c.text));
        clips.unshift(c);
        if (L.mode() === 'clip') L.update('keep');
      },
      removeClip(id) {
        clips = clips.filter((x) => x.id !== id);
        delete thumbs[id];
        if (L.mode() === 'clip') L.update(L.where());
      },
      setThumb(o) { if (o && o.id) { thumbs[o.id] = o.url; L.preview(); } },
    },
  });
})();

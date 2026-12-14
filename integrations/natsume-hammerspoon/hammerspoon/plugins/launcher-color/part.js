// 启动器 · 取色的网页那一块（插件 launcher-color；Lua 那边在 picker.lua 和 init.lua）。
// 主搜索里的「取色」命令进这一屏：回车开始取色（放大镜），取到后一条色带、四种写法；也能直接打色值。
// 插件化重构 R7 从 launcher/launcher.js 原样搬出来。
(() => {
  'use strict';
  const L = window.launcherCore;
  const { esc, hm, dayName, post, ROW, HD } = L;

  let colors = [];        // 最近取过的颜色：[{hex, t}]
  let noPermission = false;

  // ---------------------------------------------------------------- 颜色
  // 输入行能直接打色值：#9fb8a4、9fb8a4、#9fb、159 184 164、159,184,164
  function parseColor(raw) {
    const s = raw.trim();
    let m = /^#?([0-9a-f]{6}|[0-9a-f]{3})$/i.exec(s);
    if (m) {
      let h = m[1];
      if (h.length === 3) h = h.split('').map((c) => c + c).join('');
      return [0, 2, 4].map((i) => parseInt(h.slice(i, i + 2), 16));
    }
    m = /^(?:rgb\()?\s*(\d{1,3})[\s,]+(\d{1,3})[\s,]+(\d{1,3})\s*\)?$/i.exec(s);
    if (m) { const v = m.slice(1, 4).map(Number); if (v.every((x) => x <= 255)) return v; }
    return null;
  }
  const toHex = (rgb) => '#' + rgb.map((v) => v.toString(16).padStart(2, '0')).join('').toUpperCase();
  function oklch([r, g, b]) {
    const lin = (c) => { c /= 255; return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4); };
    const [R, G, B] = [lin(r), lin(g), lin(b)];
    const l = Math.cbrt(0.4122214708 * R + 0.5363325363 * G + 0.0514459929 * B);
    const m = Math.cbrt(0.2119034982 * R + 0.6806995451 * G + 0.1073969566 * B);
    const s = Math.cbrt(0.0883024619 * R + 0.2817188376 * G + 0.6299787005 * B);
    const L = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s;
    const A = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s;
    const Bb = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s;
    const C = Math.hypot(A, Bb);
    const H = C < 0.0005 ? 0 : (Math.atan2(Bb, A) * 180 / Math.PI + 360) % 360;
    return 'oklch(' + L.toFixed(2) + ' ' + C.toFixed(3).replace(/0$/, '') + ' ' + Math.round(H) + ')';
  }
  // 四种写法：显示的就是复制出去的
  function formats(rgb) {
    const hex = toHex(rgb);
    return [
      { label: 'HEX', value: hex },
      { label: 'RGB', value: 'rgb(' + rgb.join(' ') + ')' },
      { label: 'OKLCH', value: oklch(rgb) },
      { label: 'SWIFT', value: 'Color(hex: 0x' + hex.slice(1) + ')' },
    ];
  }


  const isBand = (items) => items[0] && items[0].kind === 'band';

  L.register({
    name: 'color',
    commands: [{ order: 22, name: '取色', alias: 'pick color 颜色 吸管 quse', mode: 'color' }],
    help: [{ at: 'keys', order: 60, say: '⌘R', what: '开始取色、再取一次（取色那屏）', alias: 'quse 取色' }],   // 速查（PRO-431）
    modes: {
      color: {
        label: '取色', placeholder: '打色值，或回车开始取色',
        build(raw, q) {
          const rgb = parseColor(raw);
          if (rgb) {
            // 取到之后：一条铺满整宽的色带，下面四种写法
            const hex = toHex(rgb);
            L.push({ kind: 'band', h: HD, hex });
            formats(rgb).forEach((f) => L.push({ kind: 'fmt', h: ROW, key: 'fmt:' + f.label, hex, label: f.label, value: f.value, html: esc(f.value) }));
            return;
          }
          if (noPermission) { L.push({ kind: 'none', h: ROW, html: '要先在系统设置里给 Hammerspoon 开「屏幕录制」' }); return; }
          if (q) { L.push({ kind: 'none', h: ROW, html: '不是色值：可以打 #9fb8a4 或 159 184 164' }); return; }
          if (colors.length) {
            colors.forEach((c) => L.push({ kind: 'color', h: ROW, key: 'col:' + c.hex, hex: c.hex, t: c.t, html: esc(c.hex) }));
          } else L.push({ kind: 'none', h: ROW, html: '回车在屏幕上取色，也可以直接打色值' });
        },
        header: (q) => ['取色', parseColor(q) ? '四种写法' : '屏幕'],
        hints(it, k, ek) {
          if (!it) return k('↩', '开始取色') + (L.rows() ? k('↓', '最近取过') : '') + ek;
          if (it.kind === 'fmt') return k('↩', '复制') + k('↑↓', '换写法') + k('⌘R', '再取一次');
          return k('↩', '复制') + k('⌘R', '开始取色') + ek;
        },
        // 「取之前」：刚进来一行都不选，回车就是取色；按 ↓ 进了列表才有选中行
        canNone: (items) => !isBand(items),
        before(n, how) {
          if ((n < 0 && how !== 'copy') || how === 'pick') { post({ type: 'pick' }); return true; }
          return false;
        },
        key(e, sel) {
          if (e.metaKey && (e.key === 'r' || e.key === 'R')) { L.act(sel, 'pick'); return true; }
          return false;
        },
        // 输入行左边：打出（或取到）色值就把「›」换成 20 点小色块，字换成等宽
        decorate($q, $sw, $p) {
          const rgb = parseColor($q.value);
          $sw.hidden = !rgb;
          $p.hidden = !!rgb;
          if (rgb) $sw.style.background = toHex(rgb);
          $q.classList.toggle('mono', !!rgb);
        },
      },
    },
    kinds: {
      band: { flush: true, render: (it, idx) => '<div class="band" data-k="' + idx + '" style="background:' + it.hex + '"></div>' },
      color: { html: (it) => ({ name: '<span class="chip" style="background:' + it.hex + '"></span>' + it.html, mono: true,
        kind: '颜色 · ' + esc(dayName(it.t) === '今天' ? hm(it.t) : dayName(it.t)) }),
        act: (it) => post({ type: 'copyColor', text: it.hex, hex: it.hex }), copyable: true },
      fmt: { html: (it) => ({ mono: true, kind: esc(it.label) }), act: (it) => post({ type: 'copyColor', text: it.value, hex: it.hex }), copyable: true },
    },
    // 取色回来：直接进取色那屏，带着取到的颜色（退回时是空的，停在「取之前」）
    open(o) {
      if (o.colors) colors = o.colors;
      noPermission = !!o.noPermission;
      return typeof o.color === 'string' ? { mode: 'color', query: o.color } : null;
    },
  });
})();

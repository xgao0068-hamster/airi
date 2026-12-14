// 启动器 · 汇率换算的网页那一块（插件 launcher-fx；Lua 那边在 fx.lua）。主搜索里打「100 usd」这类，排在计算器后面。
// 插件化重构 R6 从 launcher/launcher.js 原样搬出来。
(() => {
  'use strict';
  const L = window.launcherCore;
  const { esc, TWO, post } = L;

  let fx = null;          // 汇率表：{sources: [{name, date, base, rates}]}，Lua 一天拉一次，本机缓存

  // ---------------------------------------------------------------- 汇率（用户 10-25 要的）
  // 写法：100 usd、100 usd to cny、100美元、100 澳元 换 人民币、usd 100、1.5k 美元、2万 日元。
  // 不写换成什么时：不是人民币的换成人民币，不是澳元的换成澳元（用户在澳洲），最多两行。
  const CUR = {
    usd: 'USD', 美元: 'USD', 美金: 'USD', 刀: 'USD', 美刀: 'USD',
    cny: 'CNY', rmb: 'CNY', 人民币: 'CNY', 元: 'CNY', 块: 'CNY', 块钱: 'CNY',
    aud: 'AUD', 澳元: 'AUD', 澳币: 'AUD', 澳刀: 'AUD', 澳大利亚元: 'AUD',
    eur: 'EUR', 欧元: 'EUR', jpy: 'JPY', 日元: 'JPY', 日币: 'JPY', gbp: 'GBP', 英镑: 'GBP',
    hkd: 'HKD', 港币: 'HKD', 港元: 'HKD', twd: 'TWD', 台币: 'TWD', 新台币: 'TWD',
    krw: 'KRW', 韩元: 'KRW', 韩币: 'KRW', sgd: 'SGD', 新币: 'SGD', 新加坡元: 'SGD',
    nzd: 'NZD', 纽币: 'NZD', 新西兰元: 'NZD', cad: 'CAD', 加元: 'CAD', 加币: 'CAD',
    chf: 'CHF', 瑞郎: 'CHF', thb: 'THB', 泰铢: 'THB', myr: 'MYR', 马币: 'MYR', 林吉特: 'MYR',
  };
  const CUR_ZH = { USD: '美元', CNY: '人民币', AUD: '澳元', EUR: '欧元', JPY: '日元', GBP: '英镑', HKD: '港币', TWD: '新台币',
    KRW: '韩元', SGD: '新加坡元', NZD: '新西兰元', CAD: '加元', CHF: '瑞郎', THB: '泰铢', MYR: '林吉特' };
  const NO_CENTS = new Set(['JPY', 'KRW', 'TWD', 'IDR', 'VND', 'HUF', 'ISK', 'CLP']);
  function curOf(word) {
    const w = word.toLowerCase();
    if (CUR[w]) return CUR[w];
    if (/^[a-z]{3}$/.test(w) && fx && fx.sources.some((x) => x.rates[w.toUpperCase()] || x.base === w.toUpperCase())) return w.toUpperCase();
    return null;
  }
  function amountOf(t) {
    const m = /^(\d+(?:\.\d+)?)(k|w|万|千)?$/i.exec(t.replace(/[,，]/g, ''));
    if (!m) return null;
    const mul = { k: 1e3, K: 1e3, 千: 1e3, w: 1e4, W: 1e4, 万: 1e4 }[m[2]] || 1;
    return parseFloat(m[1]) * mul;
  }
  function parseFx(raw) {
    const s = raw.trim().replace(/\s+/g, ' ');
    // 金额和币种之间可以不空格：100美元、100usd
    let m = /^([\d.,，]+(?:k|w|万|千)?)\s*([a-z]{3}|[\u4e00-\u9fff]+?)(?:\s*(?:to|in|=|->|→|换成|换|兑换|兑|转成|转)\s*([a-z]{3}|[\u4e00-\u9fff]+))?$/i.exec(s);
    let amt, from, to;
    if (m) { amt = amountOf(m[1]); from = curOf(m[2]); to = m[3] ? curOf(m[3]) : null; if (m[3] && !to) return null; }
    else {
      m = /^([a-z]{3})\s*([\d.,，]+(?:k|w|万|千)?)$/i.exec(s);
      if (!m) return null;
      amt = amountOf(m[2]); from = curOf(m[1]); to = null;
    }
    if (amt === null || !from) return null;
    const targets = to ? [to] : ['CNY', 'AUD'].filter((c) => c !== from);
    return { amt, from, targets };
  }
  // 换算：先找两种货币都有的那一份（欧洲央行在前，ExchangeRate-API 补）
  function convert(amt, from, to) {
    if (!fx) return null;
    for (const src of fx.sources) {
      const r = (c) => (c === src.base ? 1 : src.rates[c]);
      if (r(from) && r(to)) return { value: amt * r(to) / r(from), rate: r(to) / r(from), src };
    }
    return null;
  }
  function fmtMoney(v, cur) {
    const d = NO_CENTS.has(cur) ? 0 : 2;
    return v.toLocaleString('en-US', { minimumFractionDigits: d, maximumFractionDigits: d });
  }
  function fxDate(src) {
    const d = new Date(src.date + 'T00:00:00');
    return isNaN(d) ? src.date : (d.getMonth() + 1) + '月' + d.getDate() + '日';
  }
  function fxRows(raw) {
    const p = parseFx(raw);
    if (!p) return [];
    const out = [];
    for (const to of p.targets) {
      if (to === p.from) continue;
      const c = convert(p.amt, p.from, to);
      if (!c) continue;
      const shown = fmtMoney(c.value, to);
      const rate = c.rate >= 1 ? c.rate.toFixed(4) : c.rate.toPrecision(4);
      out.push({ kind: 'fx', h: TWO, key: 'fx:' + to, value: shown.replace(/,/g, ''),
        html: esc(shown + ' ' + to), sub: esc(p.amt.toLocaleString('en-US', { maximumFractionDigits: 2 }) + ' ' + p.from + ' × ' + rate + ' · ' + c.src.name + ' ' + fxDate(c.src)),
        kindText: '汇率 · ' + (CUR_ZH[to] || to) });
    }
    return out;
  }


  L.register({
    name: 'fx',
    main: { afterCalc: [1, (raw) => fxRows(raw).forEach((r) => L.push(r))] },
    // 速查（PRO-431）：kind 是填进主搜索后第一行该是哪种，白盒拿它核对示例还对得上
    help: [{ at: 'type', order: 10, say: '100 usd', what: '汇率换算，也能打 100 美元 换 日元', fill: '100 usd', kind: 'fx', alias: 'huilv 汇率 美元 人民币' }],
    kinds: {
      fx: { html: (it) => ({ name: '<span class="eq">=</span>' + it.html, mono: true, sub: it.sub, kind: it.kindText }),
        hint: (it, k, ek) => k('↩', '复制结果') + ek, act: (it) => post({ type: 'copy', text: it.value }), copyable: true },
    },
    open(o) { if (o.fx === false) fx = null; else if (o.fx) fx = o.fx; },   // false：汇率换算关了
    api: {
      setFx(o) { fx = o && o.sources ? o : null; if (L.query().trim() && !L.mode()) L.update('keep'); },
    },
  });
})();

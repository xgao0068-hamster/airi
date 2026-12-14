// 页面里量气泡（bubble-web.cjs 的 Chrome 和 BubbleWK.swift 的 WKWebView 共用）：逐句调宿主页的 回话框(句)，
// 量气泡 w / h（getBoundingClientRect，不取整）和每行文字（逐字 Range 的 top 分行）。
window.__量气泡 = 句们 => 句们.map(t => {
  回话框(''); 回话框(t);
  const 泡 = document.getElementById('bubble'), bt = 泡.querySelector('.bt'), r = 泡.getBoundingClientRect(), node = bt.firstChild;
  const 行 = [];
  if (node) {
    const rg = document.createRange(); let top = null, s = 0;
    for (let i = 0; i < node.length; i++) {
      rg.setStart(node, i); rg.setEnd(node, i + 1);
      const rs = [...rg.getClientRects()].filter(x => x.width > 0 || node.data[i] !== '\n');
      if (!rs.length) continue;
      const y = rs[rs.length - 1].top;
      if (top === null) { top = y; s = i; continue }
      if (y > top + 5) { 行.push(node.data.slice(s, i)); s = i; top = y }
    }
    行.push(node.data.slice(s));
  }
  const 字 = getComputedStyle(bt);
  return { 句: t, w: r.width, h: r.height, 行数: Math.round((r.height - 48) / 20), 行, 正文宽: bt.clientWidth - parseFloat(字.paddingLeft) - parseFloat(字.paddingRight) };
});

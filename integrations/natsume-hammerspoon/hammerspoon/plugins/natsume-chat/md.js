// 很小的 Markdown（问大模型的答案卡、聊天卡共用）：段落、- / 1. 列表、``` 代码块、`行内代码`、**粗体**，
// links 开着时还认 [文字](https://…) 和裸的 https 网址：画成 <a data-url>，页面自己不跳转，点了由页面发给 Lua 去开。
// 只认 http / https，别的（javascript:、file:）原样当文字。
(() => {
  const esc = s => String(s ?? '').replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
  window.zmMd = function (src, opts) {
    const links = !!(opts && opts.links);
    const inline = t => {
      let h = esc(t).replace(/`([^`]+)`/g, '<code>$1</code>').replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>');
      if (links) {
        const link = (url, label) => `<a href="${url}" data-url="${url}">${label}</a>`;
        h = h.replace(/\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)|(^|[\s（(：:])(https?:\/\/[^\s<）)]+)/g,
          (_, label, url, pre, plain) => url ? link(url, label) : pre + link(plain, plain));
      }
      return h;
  };

    const out = [], lines = String(src).split('\n');
    let i = 0;
    while (i < lines.length) {
      const l = lines[i];
      if (/^```/.test(l)) {
        const buf = []; i++;
        while (i < lines.length && !/^```/.test(lines[i])) buf.push(lines[i++]);
        i++; out.push('<pre><code>' + esc(buf.join('\n')) + '</code></pre>');
      } else if (/^\s*[-*] /.test(l)) {
        const buf = [];
        while (i < lines.length && /^\s*[-*] /.test(lines[i])) buf.push('<li>' + inline(lines[i++].replace(/^\s*[-*] /, '')) + '</li>');
        out.push('<ul>' + buf.join('') + '</ul>');
      } else if (/^\s*\d+[.、] /.test(l)) {
        // 从原文的编号接着数：「1. … 代码块 … 2. …」被代码块断开后，第二段从 2 开始，不再全是第 1 步（第五轮批评第 14 条）
        const start = parseInt(l.match(/\d+/)[0], 10), buf = [];
        while (i < lines.length && /^\s*\d+[.、] /.test(lines[i])) buf.push('<li>' + inline(lines[i++].replace(/^\s*\d+[.、] /, '')) + '</li>');
        out.push('<ol' + (start > 1 ? ' start="' + start + '"' : '') + '>' + buf.join('') + '</ol>');
      } else if (l.trim() === '') { i++; }
      else {
        const buf = [];
        while (i < lines.length && lines[i].trim() !== '' && !/^```|^\s*[-*] |^\s*\d+[.、] /.test(lines[i])) buf.push(inline(lines[i++]));
        out.push('<p>' + buf.join('<br>') + '</p>');
      }
    }
    return out.join('');
  };
})();

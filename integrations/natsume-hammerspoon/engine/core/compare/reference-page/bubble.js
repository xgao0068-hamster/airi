// 【不再参与运行，只作对照】11-12 去网页最后一步：夏目不再开网页宿主页，这个文件从 hammerspoon/plugins/natsume/ 挪到这里，只给
// 核心的外壳对照（compare/shell-reference.js）当参考实现用——它和 语音助手/桌面宿主.html 一起定义「以前网页是怎么做的」，Rust 外壳照它逐条对。别再改它。
// 夏目的气泡 · 宿主页补丁（11-07 用户）：宿主页是生成的、不改它，natsume.lua 在页面就绪时把这段补进去。
// 1 毛玻璃：底色是纸墨的 --zm-bg 调成半透明 + backdrop-filter 模糊，外框照旧 2px 实线 --zm-rule（不透明），字色不变。
//   （11-07 实测 Hammerspoon 的透明窗口里 backdrop-filter 糊得到后面的桌面和窗口）
// 2 声音没念完不收：Lua 开始出声时调 window.natsume.holdBubble({ms})（念完再留一小会儿）；这段时间里谁要收气泡都先记着，到点再收。
//   到点时只在「这期间要过收、之后又没出新的一句」时才真收（回话框('') 那条路的效果：藏起来、告诉 Lua 气泡没了）。
(function () {
  if (window.__zmBubblePatch) return;
  window.__zmBubblePatch = true;
  const 泡 = document.getElementById('bubble');
  if (!泡) return;

  const css = document.createElement('style');
  css.id = 'zm-bubble-glass';
  css.textContent =
    // 11-07 用户：再透明一些 → 底色 68% 降到 42%，模糊加到 24px 保住字的可读性
    '#bubble{background:color-mix(in srgb,var(--zm-bg) 42%,transparent);' +
    '-webkit-backdrop-filter:blur(24px) saturate(1.3);backdrop-filter:blur(24px) saturate(1.3);' +
    'border:var(--zm-stroke-rule) solid var(--zm-rule)}' +
    '#bubble .bt,#bubble .hd{text-shadow:0 0 2px color-mix(in srgb,var(--zm-bg) 80%,transparent)}';   // 底下透出亮东西时字也读得清
  document.head.appendChild(css);

  const desc = Object.getOwnPropertyDescriptor(HTMLElement.prototype, 'hidden');
  let until = 0, wanted = false, timer = null;
  const post = m => { try { window.webkit.messageHandlers.natsume.postMessage(m) } catch (e) {} };
  function realHide() {
    timer = null;
    if (!wanted) return;
    wanted = false;
    desc.set.call(泡, true);
    post({ type: 'bubble', w: 0, h: 0 });
  }
  Object.defineProperty(泡, 'hidden', {
    configurable: true,
    get() { return desc.get.call(this); },
    set(v) {
      if (v && Date.now() < until) {           // 还在念：先不收，到点再看
        wanted = true;
        clearTimeout(timer);
        timer = setTimeout(realHide, until - Date.now());
        return;
      }
      if (!v) wanted = false;                  // 出了新的一句：之前要收的作废
      desc.set.call(this, v);
    },
  });

  window.natsume = window.natsume || {};
  window.natsume.holdBubble = function (o) {
    const ms = Math.max(0, Number(o && o.ms) || 0);
    until = Math.max(until, Date.now() + ms);
    if (wanted) { clearTimeout(timer); timer = setTimeout(realHide, until - Date.now()); }
  };
  window.natsume.releaseBubble = function () {   // 声音停了（换下一句、静音）：不再拦
    until = 0;
    if (wanted) { clearTimeout(timer); realHide(); }
  };
})

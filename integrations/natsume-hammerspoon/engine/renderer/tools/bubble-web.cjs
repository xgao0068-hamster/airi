'use strict';
// 气泡断行·网页参考（Chrome 版；真正的参考是 WKWebView，见 BubbleWK.swift）：无头 Chrome 打开真的 桌面宿主.html（加上 core/compare/reference-page/bubble.js 补丁），逐句调 回话框(句)，量：
//   气泡 w / h（getBoundingClientRect，未取整）、每行的文字（逐字 Range 的 top 分行）。
// 用法：node bubble-web.cjs <台词.json> <输出.json>
const fs = require('fs'), path = require('path');
const 依赖 = process.env.PLAYWRIGHT_CORE_PATH || 'playwright-core';
const { chromium } = require(依赖);
const W = path.resolve(__dirname, '../../..');
const [, , 台词参, 出] = process.argv;
if (!台词参 || !出) { console.error('用法：node bubble-web.cjs <台词.json> <输出.json>'); process.exit(2) }
const 句们 = JSON.parse(fs.readFileSync(台词参, 'utf8')).map(x => x.sentence);
(async () => {
  const b = await chromium.launch({ executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', headless: true, args: ['--allow-file-access-from-files'] });
  const page = await b.newPage({ viewport: { width: 420, height: 600 }, deviceScaleFactor: 2 });
  const 错 = []; page.on('pageerror', e => 错.push(e.message));
  await page.addInitScript(() => { window.__msgs = []; window.webkit = { messageHandlers: { natsume: { postMessage: m => window.__msgs.push(m) } } } });
  await page.goto('file://' + W + '/语音助手/桌面宿主.html');
  await page.waitForFunction(() => window.__msgs.some(x => x.type === 'ready'));
  await page.evaluate('(' + fs.readFileSync(W + '/engine/core/compare/reference-page/bubble.js', 'utf8') + ')()');   // 和 natsume.lua 一样包一层调用
  await page.evaluate(() => document.fonts.ready);
  await page.evaluate(fs.readFileSync(path.join(__dirname, 'bubble-measure.js'), 'utf8'));
  const 结果 = await page.evaluate(句们 => window.__量气泡(句们), 句们);
  fs.writeFileSync(出, JSON.stringify({ 网页应用: await b.version(), 页面错误: 错, 结果 }, null, 1));
  console.log(JSON.stringify({ 句: 结果.length, 页面错误: 错.length, 行数分布: 结果.reduce((c, x) => (c[x.行数] = (c[x.行数] || 0) + 1, c), {}) }));
  await b.close();
})().catch(e => { console.error(e); process.exit(1) });
